//
//  VistaActividad+Registro.swift — Registro de Actividad: filtros y correlación.
//
//  La lógica vive en `RegistroActividad.swift`; aquí solo hay presentación:
//  barra con chips, grupos perezosos, detalle plegado y controles con iconos de
//  IconoBrida. El texto visible es el mínimo: cifras y sustantivos de una palabra.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Etiquetas visibles

extension IntervaloFechasRegistro {
    nonisolated var titulo: String {
        switch self {
        case .todo: TextosZona02c.t("registro.intervalo-todo")
        case .veinticuatroHoras: TextosZona02c.t("registro.intervalo-24h")
        case .sieteDias: TextosZona02c.t("registro.intervalo-7d")
        case .treintaDias: TextosZona02c.t("registro.intervalo-30d")
        }
    }
}

extension EtapaVidaRegistro {
    nonisolated var titulo: String {
        switch self {
        case .descarga: TextosZona02c.t("registro.etapa-descarga")
        case .instalacion: TextosZona02c.t("registro.etapa-instalacion")
        case .carga: TextosZona02c.t("registro.etapa-carga")
        case .generacion: TextosZona02c.t("registro.etapa-generacion")
        }
    }
}

// MARK: - Vista

/// Lo último que calculó el registro. Vive más que la vista: al volver a Actividad se pinta tal como estaba.
@Observable
@MainActor
final class CalculoRegistro {
    var resultado = ResultadoRegistro.vacio
    var calculando = false
}

struct PanelRegistroBrida: View {
    let eventos: [EventoActividad]
    /// La auditoría del Asistente que acompaña al registro: se exporta con él, también sus pasos internos.
    let auditoriaAsistente: [RegistroAuditoriaAsistente]
    @State var calculo = CalculoRegistro()

    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?

    @AppStorage(ClavesRegistro.plegada) private var barraPlegada = false
    @AppStorage(ClavesRegistro.clase) private var claseCruda = ""
    @AppStorage(ClavesRegistro.elemento) private var elementoCrudo = ""
    @AppStorage(ClavesRegistro.estado) private var estadoCrudo = ""
    @AppStorage(ClavesRegistro.intervalo) private var intervaloCrudo = ""
    @AppStorage(ClavesRegistro.operacion) private var operacionCrudo = ""
    @AppStorage(ClavesRegistro.busqueda) private var busqueda = ""
    @AppStorage(ClavesRegistro.detalles) private var detallesAbiertos = false

    @State private var versionEventos = 0
    @State private var gruposAbiertos: Set<String> = []
    @State private var gruposCompletos: Set<String> = []
    @State private var filasAbiertas: Set<String> = []
    @State private var verTodas = false
    @State private var errorExportacion: String?

    private var resultado: ResultadoRegistro { calculo.resultado }
    private var calculando: Bool { calculo.calculando }

    private static let maxGrupos = 5
    private static let maxFilas = 5

    private var filtros: FiltrosRegistro {
        FiltrosRegistro(
            busqueda: busqueda,
            clase: ClaseElementoRegistro(rawValue: claseCruda),
            elemento: elementoCrudo.isEmpty ? nil : elementoCrudo,
            severidad: SeveridadEvento(rawValue: estadoCrudo),
            intervalo: IntervaloFechasRegistro(rawValue: intervaloCrudo) ?? .todo,
            operacion: operacionCrudo.isEmpty ? nil : operacionCrudo
        )
    }

    private var claveCalculo: String {
        "\(versionEventos)|\(filtros.busqueda)|\(filtros.clase?.rawValue ?? "")|\(filtros.elemento ?? "")|"
            + "\(filtros.severidad?.rawValue ?? "")|\(filtros.intervalo.rawValue)|\(filtros.operacion ?? "")"
    }

    private var visibles: [OperacionRegistro] {
        verTodas ? resultado.operaciones : Array(resultado.operaciones.prefix(Self.maxGrupos))
    }

    private var cadena: CadenaAutopiloto? {
        CadenaAutopiloto.desde(almacen.asistente)
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                barra
                Button(TextosZona02c.t("registro.exportar"), action: exportar)
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    // Centrado con el campo de al lado, que es más alto.
                    .frame(height: Estilo.altoCampoBusqueda)
                    .disabled(calculando)
            }
            if let cadena { cadenaAutopiloto(cadena) }
            contenido
            if let errorExportacion {
                Text(errorExportacion)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
        }
        .task(id: claveCalculo) { await recalcular() }
        .onChange(of: eventos) { versionEventos += 1 }
        .onChange(of: busqueda) { verTodas = false }
        .onChange(of: claseCruda) { verTodas = false }
        .onChange(of: elementoCrudo) { verTodas = false }
        .onChange(of: estadoCrudo) { verTodas = false }
        .onChange(of: intervaloCrudo) { verTodas = false }
        .onChange(of: operacionCrudo) { verTodas = false }
    }

    @MainActor
    private func recalcular() async {
        let eventos = self.eventos
        let filtros = self.filtros
        let ahora = almacen.ahora()
        calculo.calculando = true
        let salida = await Task.detached(priority: .userInitiated) {
            RegistroEdicion.procesar(eventos: eventos, filtros: filtros, ahora: ahora)
        }.value
        guard !Task.isCancelled else { return }
        calculo.resultado = salida
        calculo.calculando = false
    }

    private var barra: some View {
        BarraFiltrosBrida(
            consulta: $busqueda,
            indicacion: TextosZona02c.t("registro.filtrar"),
            seccion: TextosZona02c.t("actividad.subtitulo"),
            activos: filtrosActivos,
            vista: .constant(.lista),
            recuento: resumen.recuento,
            plegada: $barraPlegada,
            mostrarBusqueda: true,
            mostrarVista: false,
            limpiar: limpiarFiltros,
            orden: { EmptyView() },
            filtros: { opcionesFiltros })
    }

    private var resumen: ResumenSeleccionActividad {
        ResumenSeleccionActividad.calcular(filtros: filtros, resultado: resultado)
    }

    private var filtrosActivos: [FiltroActivoBrida] {
        var activos: [FiltroActivoBrida] = []
        if let clase = filtros.clase {
            activos.append(FiltroActivoBrida(id: "clase", titulo: PalabrasServicio.texto(clase.rawValue)) { claseCruda = "" })
        }
        if let elemento = filtros.elemento {
            let titulo = resultado.titulosElemento[elemento] ?? elemento
            activos.append(FiltroActivoBrida(id: "elemento", titulo: titulo) { elementoCrudo = "" })
        }
        if let severidad = filtros.severidad {
            activos.append(FiltroActivoBrida(id: "estado", titulo: Self.titulo(severidad)) {
                estadoCrudo = ""
            })
        }
        if filtros.intervalo != .todo {
            activos.append(FiltroActivoBrida(id: "fechas", titulo: filtros.intervalo.titulo) {
                intervaloCrudo = ""
            })
        }
        if filtros.operacion != nil {
            activos.append(FiltroActivoBrida(id: "operacion", titulo: TextosZona02c.t("registro.op")) {
                operacionCrudo = ""
            })
        }
        return activos
    }

    @ViewBuilder private var opcionesFiltros: some View {
        EtiquetaBrida(TextosZona02c.t("registro.clase"))
        FiltroOpcionBrida(titulo: TextosZona02c.t("registro.todas"), recuento: resultado.total, elegida: filtros.clase == nil) {
            claseCruda = ""
        }
        ForEach(resultado.clases) { opcion in
            FiltroOpcionBrida(titulo: opcion.titulo, recuento: opcion.cuenta,
                              elegida: filtros.clase?.rawValue == opcion.id) {
                claseCruda = filtros.clase?.rawValue == opcion.id ? "" : opcion.id
            }
        }

        EtiquetaBrida(TextosZona02c.t("registro.elemento"))
        FiltroOpcionBrida(titulo: TextosZona02c.t("registro.todos"), recuento: resultado.total, elegida: filtros.elemento == nil) {
            elementoCrudo = ""
        }
        ForEach(resultado.elementos) { opcion in
            FiltroOpcionBrida(titulo: opcion.titulo, recuento: opcion.cuenta,
                              elegida: filtros.elemento == opcion.id) {
                elementoCrudo = filtros.elemento == opcion.id ? "" : opcion.id
            }
        }

        EtiquetaBrida(TextosZona02c.t("registro.estado"))
        FiltroOpcionBrida(titulo: TextosZona02c.t("registro.todos"), recuento: resultado.total, elegida: filtros.severidad == nil) {
            estadoCrudo = ""
        }
        ForEach(resultado.estados) { opcion in
            FiltroOpcionBrida(titulo: opcion.titulo, recuento: opcion.cuenta,
                              elegida: filtros.severidad?.rawValue == opcion.id) {
                estadoCrudo = filtros.severidad?.rawValue == opcion.id ? "" : opcion.id
            }
        }

        EtiquetaBrida(TextosZona02c.t("registro.fechas"))
        ForEach(resultado.intervalos) { opcion in
            FiltroOpcionBrida(titulo: opcion.titulo, recuento: opcion.cuenta,
                              elegida: filtros.intervalo.rawValue == opcion.id) {
                intervaloCrudo = opcion.id
            }
        }

        EtiquetaBrida(TextosZona02c.t("registro.op"))
        FiltroOpcionBrida(titulo: TextosZona02c.t("registro.todo"), recuento: resultado.total,
                          elegida: filtros.operacion == nil) {
            operacionCrudo = ""
        }
        ForEach(resultado.operacionesDisponibles) { opcion in
            FiltroOpcionBrida(titulo: opcion.titulo, recuento: opcion.cuenta,
                              elegida: filtros.operacion == opcion.id) {
                operacionCrudo = filtros.operacion == opcion.id ? "" : opcion.id
            }
        }
    }

    private var contenido: some View {
        Group {
            if resultado.total == 0 {
                estadoVacio(resumen)
            } else if visibles.isEmpty {
                estadoVacio(resumen)
            } else {
                FilasRecicladas(visibles, id: { "\($0.id)" }, altoEstimado: 44) { operacion, _ in
                    VStack(alignment: .leading, spacing: 0) {
                        filaOperacion(operacion)
                        if operacion.id != visibles.last?.id { ReglaBrida() }
                    }
                }
                if resultado.operaciones.count > Self.maxGrupos {
                    Button(verTodas ? TextosZona02c.t("registro.menos") : TextosZona02c.t("registro.mas")) { verTodas.toggle() }
                        .buttonStyle(.bridaSecundario)
                }
            }
        }
    }

    /// Estado vacío con causa y acción: sin datos o sin coincidencias para la
    /// selección. La selección se lee en lenguaje de la persona, no en claves.
    private func estadoVacio(_ resumen: ResumenSeleccionActividad) -> some View {
        // El mismo bloque que los demás vacíos: icono, qué pasa y qué hacer. Va dentro de su panel, sin otra caja.
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                IconoVacioSeccion(seccion: "actividad", icono: nil)
                Text(resumen.titulo)
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if !resumen.sinDatos {
                Text(resumen.contraste)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !resumen.partes.isEmpty {
                Text(resumen.detalle)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !resumen.descripcion.isEmpty {
                Text(resumen.descripcion)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if resumen.hayFiltros {
                Button(TextosZona02c.t("registro.limpiar-filtros"), action: limpiarFiltros)
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("registro.limpiar-filtros-actividad"))
                    .fixedSize()
            }
            if resumen.sinDatos {
                Button(ContratoUX.volverALeer) { Task { await almacen.cargarActividad() } }
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
            }
        }
        .padding(.vertical, Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(resumen.sinDatos ? TextosZona02c.t("registro.sin-actividad") : TextosZona02c.t("registro.sin-registros"))
    }

    private func exportar() {
        errorExportacion = nil
        guard ExportacionActividad.volumenTroncalMontado() else {
            errorExportacion = TextosZona02c.t("registro.error-disco")
            return
        }
        do {
            try FileManager.default.createDirectory(
                atPath: ExportacionActividad.carpetaPorDefecto,
                withIntermediateDirectories: true)
        } catch {
            errorExportacion = TextosZona02c.t("registro.error-exportar")
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "actividad.json"
        panel.directoryURL = URL(fileURLWithPath: ExportacionActividad.carpetaPorDefecto,
                                 isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard ExportacionActividad.destinoPermitido(url) else {
            errorExportacion = TextosZona02c.t("registro.error-destino")
            return
        }
        do {
            try ExportacionActividad.datos(resultado.exportables, auditoria: auditoriaAsistente, filtros: filtros, ahora: almacen.ahora())
                .write(to: url, options: .atomic)
        } catch {
            errorExportacion = TextosZona02c.t("registro.error-exportar")
        }
    }

    // MARK: Cadena del autopiloto

    private func cadenaAutopiloto(_ cadena: CadenaAutopiloto) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            IconoPixel(.asistente).foregroundStyle(Estilo.textoSecundario)
            Text(TextosZona02c.t("registro.diagnostico")).font(Estilo.procedencia)
            Text(cadena.idDiagnostico).font(Estilo.mono(11)).lineLimit(1)
            if let plan = cadena.planId {
                Text(TextosZona02c.t("registro.plan")).font(Estilo.procedencia)
                Text(plan).font(Estilo.mono(11)).lineLimit(1)
            }
            if let huella = cadena.huella {
                Text(TextosZona02c.t("registro.huella")).font(Estilo.procedencia)
                Text(huella).font(Estilo.mono(11)).lineLimit(1)
            }
            if let trabajo = cadena.trabajo {
                Text(TextosZona02c.t("registro.resultado")).font(Estilo.procedencia)
                Text(trabajo).font(Estilo.mono(11)).lineLimit(1)
            }
            Spacer(minLength: Estilo.espacioMicro)
            Button(TextosZona02c.t("actividad.abrir")) { abrirAsistente(cadena) }
                .buttonStyle(.bridaSecundario)
        }
        .padding(Estilo.espacioControl)
        .background(Estilo.superficieSecundaria, in: Estilo.forma(.control))
    }

    private func abrirAsistente(_ cadena: CadenaAutopiloto) {
        secciones?.abrirAsistente(.diagnostico, consulta: cadena.objetivo)
    }

    // MARK: Filas

    private func filaOperacion(_ operacion: OperacionRegistro) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            cabecera(operacion)
            if gruposAbiertos.contains(operacion.id) {
                let ids = operacion.autopiloto
                if !ids.vacio {
                    HStack(spacing: Estilo.espacioControl) {
                        if let diagnostico = ids.diagnostico { chipID("D", diagnostico) }
                        if let plan = ids.plan { chipID("P", plan) }
                        if let huella = ids.huella { chipID("H", huella) }
                        if let trabajo = ids.trabajo { chipID("T", trabajo) }
                    }
                    .padding(.leading, Estilo.espacioGrupo + 8)
                }
                let colapsadas = RegistroEdicion.colapsarRepetidos(operacion.eventos)
                let filas = gruposCompletos.contains(operacion.id)
                    ? colapsadas : Array(colapsadas.prefix(Self.maxFilas))
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(filas) { fila in
                        self.fila(fila.evento, repeticiones: fila.repeticiones)
                    }
                }
                if colapsadas.count > filas.count {
                    Button {
                        gruposCompletos.insert(operacion.id)
                    } label: {
                        IconoPixel(.masResultados)
                    }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                    .accessibilityLabel(TextosZona02c.t("registro.mas"))
                }
            }
        }
        .modifier(AireDeFilaRegistro())
    }

    private func desenlace(_ desenlace: DesenlaceRegistro) -> some View {
        let (icono, clave, color): (IconoBrida, String, Color) = switch desenlace {
        case .bien: (.aplicado, "registro.desenlace.bien", Estilo.estadoActivo)
        case .avisos: (.aviso, "registro.desenlace.aviso", Estilo.estadoTrabajando)
        case .fallo: (.error, "registro.desenlace.error", Estilo.estadoError)
        case .enCurso: (.enCurso, "registro.desenlace.en-curso", Estilo.estadoTrabajando)
        case .aplazado: (.pausa, "registro.desenlace.aplazado", Estilo.textoSecundario)
        case .cancelado: (.detenerTrabajo, "registro.desenlace.cancelado", Estilo.textoSecundario)
        case .deshecho: (.muestraAnterior, "registro.desenlace.deshecho", Estilo.textoSecundario)
        }
        return HStack(spacing: Estilo.espacioMicro) {
            IconoPixel(icono)
            Text(TextosZona02c.t(clave)).font(Estilo.procedencia)
        }
        .foregroundStyle(color)
    }

    private func chipID(_ etiqueta: String, _ id: String) -> some View {
        Text(TextosZona02c.t("registro.chip-id", etiqueta, TextoLegible.limpiar(id)))
            .font(Estilo.procedencia)
            .foregroundStyle(Estilo.textoSecundario)
            .lineLimit(1)
            .padding(.horizontal, Estilo.espacioMicro + 2)
            .padding(.vertical, Estilo.espacioMicro)
            .background(Estilo.superficieSecundaria, in: Estilo.forma(.control))
    }

    private func cabecera(_ operacion: OperacionRegistro) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(operacion.clase == .motor ? .motores
                           : operacion.clase == .harness ? .harnesses : .actividad)
                    .foregroundStyle(Estilo.textoSecundario)
                VStack(alignment: .leading, spacing: 2) {
                    relato(operacion.reciente)
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                        .tooltipBrida(operacion.correlacionInferida && operacion.veces > 1
                                      ? TextosZona02c.t("registro.agrupacion-aproximada") : nil)
                    HStack(spacing: Estilo.espacioControl) {
                        Text(operacion.cuando)
                        // Que salió bien ya lo dice la frase.
                        if let final = operacion.desenlace, final != .bien || operacion.frase == nil { desenlace(final) }
                    }
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
                }
                Spacer(minLength: Estilo.espacioMicro)
                if let motor = operacion.motor {
                    BotonFichaUniversal(
                        entidad: IdFichaUniversal(tipo: .motor, referencia: motor,
                                                  titulo: operacion.titulo),
                        compacto: true)
                }
                Button {
                    if gruposAbiertos.contains(operacion.id) {
                        gruposAbiertos.remove(operacion.id)
                    } else {
                        gruposAbiertos.insert(operacion.id)
                    }
                } label: {
                    IconoPixel(gruposAbiertos.contains(operacion.id) ? .desplegableAbierto : .desplegableCerrado)
                        .foregroundStyle(Estilo.textoSecundario)
                }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                .accessibilityLabel(TextosZona02c.t("registro.grupo"))
            }
        }
    }

    private func fila(_ evento: EventoRegistro, repeticiones: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            Text(evento.fechaTexto)
                .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                .monospacedDigit()
                .frame(width: Estilo.escalado(104), alignment: .leading)
                .tooltipBrida(FormatoNumeros.fecha(texto: evento.evento.fecha))
            if evento.evento.severidad == .error {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError)
            } else if evento.evento.severidad == .aviso {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
            }
            if repeticiones > 1 {
                Text("×\(repeticiones)")
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 2) {
                relato(evento)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                if (detallesAbiertos || filasAbiertas.contains(evento.id)),
                   let detalle = Self.anotado(evento.evento) {
                    PresentacionEvento.composicion(
                        PresentacionEvento.segmentosDetalleActividad(
                            detalle, nombres: almacen.nombresModelos))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Estilo.espacioMicro)
            if Self.anotado(evento.evento) != nil {
                Button {
                    if filasAbiertas.contains(evento.id) {
                        filasAbiertas.remove(evento.id)
                    } else {
                        filasAbiertas.insert(evento.id)
                    }
                } label: {
                    IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario)
                }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                .accessibilityLabel(TextosZona02c.t("registro.detalle"))
            }
        }
        .padding(.leading, Estilo.espacioGrupo + 4)
        .padding(.vertical, Estilo.espacioMicro)
    }

    /// Qué pasó, a qué y cómo acabó.
    private func relato(_ evento: EventoRegistro) -> Text {
        PresentacionEvento.relato(evento.evento, nombres: almacen.nombresModelos)
    }

    /// Lo que anotó el programa que lo hizo: se enseña solo al pedir el detalle.
    static func anotado(_ evento: EventoActividad) -> String? {
        let partes = [evento.frase == nil ? nil : evento.resumen, evento.detalleRedactado].compactMap(\.self).filter { !$0.isEmpty }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }

    private func limpiarFiltros() {
        busqueda = ""
        claseCruda = ""
        elementoCrudo = ""
        estadoCrudo = ""
        intervaloCrudo = ""
        operacionCrudo = ""
        verTodas = false
    }

    private static func titulo(_ severidad: SeveridadEvento) -> String {
        switch severidad {
        case .info: TextosZona02c.t("registro.severidad-info")
        case .aviso: TextosZona02c.t("evento.aviso")
        case .error: TextosZona02c.t("comun.error")
        }
    }
}

/// El aire de una fila de Actividad, el mismo arriba y abajo: la regla va fuera de la fila.
struct AireDeFilaRegistro: ViewModifier {
    func body(content: Content) -> some View { content.padding(.vertical, Estilo.espacioControl + 2) }
}
