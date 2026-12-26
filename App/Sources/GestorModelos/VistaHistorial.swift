//
//  VistaHistorial.swift — Historial de operaciones, solo lectura
//
//  Línea temporal unificada del contrato `historial-operaciones --json`:
//  descargas, pruebas, benchmarks, generaciones, instalaciones,
//  verificaciones, migraciones y recomendaciones, ordenadas de la más
//  reciente a la más antigua. Filtros por tipo y resultado, estado vacío /
//  carga / error honesto, enlace a trabajo solo lectura (nunca cancelar
//  ni cancelar), y «Deshacer» solo aparece cuando el backend publica una
//  reversión disponible y su preparación permite confirmarla.
//

import GestorModelosCore
import SwiftUI

struct VistaHistorial: View {
    let historial: AlmacenHistorial
    @Environment(AlmacenApp.self) private var almacen

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("historial.titulo"),
                   detalle: detallePanel) {
            contenido
        }
        .hojaBrida(item: Binding(
            get: { historial.solicitudDeshacer },
            set: { if $0 == nil { historial.cancelarPreparacionDeshacer() } }
        ), titulo: TextosZona02d.t("historial.confirmar-reversion")) { solicitud in
            ContenidoVivoHoja {
                ConfirmacionDeshacerHistorialVista(
                    solicitud: solicitud,
                    ejecutando: historial.ejecutandoReversionId == solicitud.id
                ) { confirmacion in
                    await historial.ejecutarDeshacer(solicitud, confirmacion: confirmacion)
                }
            }
        }
        .onAppear { historial.reanudarSeguimientoReversion() }
        .onDisappear { historial.detenerSeguimientoReversion() }
    }

    private var detallePanel: String {
        if let capturado = historial.capturado, !capturado.isEmpty {
            return TextosZona02d.t("historial.actualizado", "\(FormatoNumeros.fecha(texto: capturado))")
        }
        return TextosZona02d.t("historial.solo-lectura")
    }

    @ViewBuilder
    private var contenido: some View {
        switch historial.fase {
        case .cargando:
            EstadoCargando(seccion: TextosZona02d.t("historial.cargando"))
        case .error:
            EstadoSinDatos(
                titulo: TextosZona02d.t("historial.no-se-pudo-leer"),
                causa: historial.detalle ?? TextosZona02d.t("historial.error-sin-fuente"),
                esError: true
            ) { Task { await historial.cargar() } }
        case .inicial, .listo:
            if historial.entradas.isEmpty {
                EstadoSinDatos(
                    titulo: TextosZona02d.t("historial.vacio-titulo"),
                    causa: TextosZona02d.t("historial.vacio-causa"),
                    esError: false
                ) { Task { await historial.cargar() } }
            } else {
                FiltroHistorial(historial: historial)
                if historial.truncado {
                    Text(TextosZona02d.t("historial.recortado"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                listaEntradas
                notaPie
            }
        }
    }

    // MARK: - Filtros

    private struct FiltroHistorial: View {
        let historial: AlmacenHistorial

        private var opcionesTipo: [(valor: String?, titulo: String)] {
            [(nil, TextosZona02d.t("historial.todos-tipos"))] + historial.tiposPresentes.map {
                ($0.tipo, TextosZona02d.t("modalidad.texto", "\(HistorialPresentacion.etiquetaTipo($0.tipo))", "\(FormatoNumeros.entero($0.cantidad))"))
            }
        }

        private var opcionesResultado: [(valor: String?, titulo: String)] {
            [(nil, TextosZona02d.t("historial.todos-resultados"))] + historial.resultadosPresentes.map {
                ($0.resultado, TextosZona02d.t("modalidad.texto", "\(HistorialPresentacion.etiquetaResultado($0.resultado))", "\(FormatoNumeros.entero($0.cantidad))"))
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                CampoBusquedaBrida(
                    texto: Binding(
                        get: { historial.busqueda },
                        set: { historial.busqueda = $0; historial.limiteVisibles = 40 }),
                    indicacion: TextosZona02d.t("historial.buscar"))
                FlujoBrida(espacio: Estilo.espacioControl) {
                    MenuBrida(TextosZona02d.t("plan-catalogo.tipo"), opciones: opcionesTipo, seleccion: Binding(
                        get: { historial.filtroTipo },
                        set: { historial.filtroTipo = $0 }
                    ))
                    MenuBrida(TextosZona02d.t("comun.resultado"), opciones: opcionesResultado, seleccion: Binding(
                        get: { historial.filtroResultado },
                        set: { historial.filtroResultado = $0 }
                    ))
                    if historial.hayFiltrosActivos {
                        Button { historial.limpiarFiltros() } label: { Text(TextosZona02d.t("historial.limpiar")) }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(TextosZona02d.t("historial.quitar-filtros"))
                    }
                    Text(TextosZona02d.t("x.recuento", FormatoNumeros.entero(historial.entradasFiltradas.count), FormatoNumeros.entero(historial.entradas.count)))
                        .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                        .monospacedDigit()
                }
            }
        }
    }

    // MARK: - Entradas

    /// Grupos ya plegados; «Ver todas» los abre sin salir del historial.
    @State private var gruposAbiertos: Set<String> = []

    @ViewBuilder
    private var listaEntradas: some View {
        let filtradas = historial.entradasFiltradas
        if filtradas.isEmpty {
            EstadoSinDatos(
                titulo: TextosZona02d.t("historial.sin-coincidencias"),
                causa: TextosZona02d.t("historial.sin-coincidencias-causa"),
                esError: false,
                accion: TextosZona02d.t("filtros.limpiar-filtros")
            ) { historial.limpiarFiltros() }
        } else {
            let visibles = Array(filtradas.prefix(historial.limiteVisibles))
            ListaBrida(HistorialEdicion.agruparRepetidas(visibles)) { grupo in
                if grupo.veces == 1 {
                    fila(grupo.reciente)
                } else {
                    filaGrupo(grupo)
                }
            }
            if filtradas.count > historial.limiteVisibles {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Button(TextosZona02d.t("historial.mostrar-mas")) { historial.mostrarMas() }
                        .buttonStyle(.bridaSecundario)
                        .tooltipBrida(TextosZona02d.t("historial.mostrar-mas-pista"))
                    Text(TextosZona02d.t("historial.mostrando", "\(FormatoNumeros.entero(historial.limiteVisibles))", "\(FormatoNumeros.entero(filtradas.count))"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
    }

    /// Varias operaciones idénticas seguidas: una fila con su recuento y la
    /// posibilidad de abrirlas, en vez de repetir la misma línea 200 veces.
    private func filaGrupo(_ grupo: GrupoHistorial) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                ConteoBrida(TextosZona02d.cantidad(grupo.veces, uno: "historial.seguidas-uno", varios: "historial.seguidas-otros"))
                Text(RegistroEdicion.tramo([grupo.antigua, grupo.reciente].compactMap { FormatoNumeros.parsearFecha($0.fecha) })
                    ?? FormatoNumeros.fecha(texto: grupo.reciente.fecha))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: Estilo.espacioControl)
                Button(gruposAbiertos.contains(grupo.id) ? TextosZona02d.t("motores.ocultar") : TextosZona02d.t("historial.ver-todas")) {
                    if gruposAbiertos.contains(grupo.id) { gruposAbiertos.remove(grupo.id) }
                    else { gruposAbiertos.insert(grupo.id) }
                }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(gruposAbiertos.contains(grupo.id)
                                    ? TextosZona02d.t("historial.ocultar-repetidas", "\(grupo.veces)")
                                    : TextosZona02d.t("historial.ver-repetidas", "\(grupo.veces)"))
            }
            fila(grupo.reciente)
            if gruposAbiertos.contains(grupo.id) {
                ForEach(Array(grupo.entradas.dropFirst())) { entrada in
                    ReglaBrida()
                    fila(entrada)
                }
            }
        }
    }

    private func fila(_ entrada: EntradaHistorialOperaciones) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            // A 900 pt con inspector, la fila entera no cabe: las insignias y
            // los botones pasan a una segunda línea con FlujoBrida, sin recortes.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    fechaVista(entrada)
                    cuerpoVista(entrada)
                    accionesVista(entrada)
                }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                        fechaVista(entrada)
                        cuerpoVista(entrada)
                    }
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        insignia(entrada.resultado)
                        if entrada.reversible == true {
                            InsigniaBrida(TextosZona02d.t("historial.reversible"), tono: .neutro)
                        }
                        if entrada.reversible == true,
                           let reversion = entrada.reversibilidad,
                           reversion.estado?.lowercased() != "no_disponible" {
                            Button {
                                Task { await historial.prepararDeshacer(entrada) }
                            } label: {
                                Text(historial.preparandoReversionId == entrada.id ? TextosZona02d.t("voz.preparando") : TextosZona02d.t("historial.deshacer"))
                            }
                            .buttonStyle(.bridaSecundario)
                            .disabled(historial.preparandoReversionId != nil || historial.solicitudDeshacer != nil
                                      || historial.ejecutandoReversionId != nil)
                            .tooltipBrida(TextosZona02d.t("historial.preparar-pista"))
                            .accessibilityLabel(TextosZona02d.t("historial.deshacer-operacion", entrada.frase ?? entrada.titulo))
                        }
                        if let trabajoId = entrada.jobId, !trabajoId.isEmpty {
                            Button {
                                mostrarTrabajo(trabajoId)
                            } label: { Text(TextosZona02d.t("historial.ver-trabajo")) }
                                .buttonStyle(.bridaSecundario)
                                .tooltipBrida(TextosZona02d.t("historial.ver-trabajo-pista"))
                                .accessibilityLabel(TextosZona02d.t("historial.ver-trabajo-accesible", "\(trabajoId)"))
                        }
                    }
                }
            }
            if let trabajoId = entrada.jobId,
               historial.trabajoDetalleId == trabajoId {
                inspector(trabajoId: trabajoId)
            }
            if historial.resultadoReversionId == entrada.id, let resultado = historial.resultadoReversion {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02d.t("historial.reversion"))
                    Text(resultado).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if entrada.reversibilidad?.estado?.lowercased() == "no_disponible",
               let motivo = entrada.reversibilidad?.error?.mensaje, !motivo.isEmpty {
                Text(TextosZona02d.t("historial.no-se-puede-deshacer", "\(motivo)"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func fechaVista(_ entrada: EntradaHistorialOperaciones) -> some View {
        Text(FormatoNumeros.fecha(texto: entrada.fecha))
            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            .monospacedDigit()
            .frame(width: Estilo.escalado(118), alignment: .leading)
            .tooltipBrida(FormatoNumeros.fecha(texto: entrada.fecha))
    }

    private func detallePresentado(_ entrada: EntradaHistorialOperaciones) -> String? {
        if let estructurado = PresentacionEvento.detalleGeneracion(entrada, nombresModelos: almacen.nombresModelos) {
            return estructurado
        }
        guard let detalle = entrada.detalle, !detalle.isEmpty else { return nil }
        if PresentacionEvento.detalleRedundante(entrada) { return nil }
        if entrada.tipo == "generacion" {
            return PresentacionEvento.detalleGeneracionTexto(detalle, nombres: almacen.nombresModelos)
        }
        return PresentacionEvento.nombrandoMotorInicial(detalle)
    }

    private func cuerpoVista(_ entrada: EntradaHistorialOperaciones) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(entrada.frase ?? entrada.titulo)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            if let detalle = detallePresentado(entrada), !detalle.isEmpty {
                Text(detalle)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if entrada.frase == nil { asunto(entrada) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// De qué tipo es y de qué habla una entrada de un servicio que todavía no lo cuenta en una frase.
    private func asunto(_ entrada: EntradaHistorialOperaciones) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(PresentacionEvento.procedencia(tipo: entrada.tipo, titulo: entrada.titulo, fuente: entrada.fuente))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            // En una generación con detalle estructurado, el modelo ya va en la línea de detalle:
            // repetirlo aquí sería redundante. El id crudo queda en el tooltip.
            let enDetalle = PresentacionEvento.detalleGeneracion(entrada, nombresModelos: almacen.nombresModelos) != nil
            if !enDetalle, let objeto = PresentacionEvento.objetoHistorial(entrada, nombres: almacen.nombresModelos) {
                HStack(spacing: Estilo.espacioMicro) {
                    Text(objeto.nombre)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(objeto.formatos, id: \.self) { ConteoBrida($0) }
                }
                .tooltipBrida(entrada.objeto ?? objeto.nombre)
            }
        }
    }

    @ViewBuilder
    private func accionesVista(_ entrada: EntradaHistorialOperaciones) -> some View {
        insignia(entrada.resultado)
        if entrada.reversible == true {
            InsigniaBrida(TextosZona02d.t("historial.reversible"), tono: .neutro)
        }
        if entrada.reversible == true,
           let reversion = entrada.reversibilidad,
           reversion.estado?.lowercased() != "no_disponible" {
            Button {
                Task { await historial.prepararDeshacer(entrada) }
            } label: {
                Text(historial.preparandoReversionId == entrada.id ? TextosZona02d.t("voz.preparando") : TextosZona02d.t("historial.deshacer"))
            }
            .buttonStyle(.bridaSecundario)
            .disabled(historial.preparandoReversionId != nil || historial.solicitudDeshacer != nil
                      || historial.ejecutandoReversionId != nil)
            .tooltipBrida(TextosZona02d.t("historial.preparar-pista"))
            .accessibilityLabel(TextosZona02d.t("historial.deshacer-operacion", entrada.frase ?? entrada.titulo))
        }
        if let trabajoId = entrada.jobId, !trabajoId.isEmpty {
            Button {
                mostrarTrabajo(trabajoId)
            } label: { Text(TextosZona02d.t("historial.ver-trabajo")) }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02d.t("historial.ver-trabajo-pista"))
                .accessibilityLabel(TextosZona02d.t("historial.ver-trabajo-accesible", "\(trabajoId)"))
        }
    }

    private func insignia(_ resultado: String) -> some View {
        AnyView(
            Group {
                switch HistorialPresentacion.tonoResultado(resultado) {
                case .activo:
                    InsigniaBrida(HistorialPresentacion.etiquetaResultado(resultado), tono: .activo)
                case .trabajando:
                    InsigniaBrida(HistorialPresentacion.etiquetaResultado(resultado), tono: resultado == "aplazado" ? .pausa : .trabajando)
                case .error:
                    InsigniaBrida(HistorialPresentacion.etiquetaResultado(resultado), tono: .error)
                case .info:
                    EmptyView()
                case .desconocido:
                    InsigniaBrida(HistorialPresentacion.etiquetaResultado(resultado), tono: .neutro)
                }
            }
        )
    }

    private func mostrarTrabajo(_ jobId: String) {
        if historial.trabajoDetalleId == jobId {
            historial.cerrarTrabajo()
            return
        }
        Task { await historial.cargarTrabajo(jobId) }
    }

    // MARK: - Inspector de trabajo

    @ViewBuilder
    private func inspector(trabajoId id: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            ReglaBrida()
            Text(TextosZona02d.t("historial.inspector-titulo"))
                .font(Estilo.etiqueta).foregroundStyle(Estilo.textoSecundario)
            switch historial.trabajoDetalleFase {
            case .cargando:
                EstadoCargando(seccion: TextosZona02d.t("historial.cargando-trabajo"))
            case .error:
                EstadoSinDatos(
                    titulo: TextosZona02d.t("historial.no-se-pudo-consultar-trabajo"),
                    causa: historial.trabajoDetalleError ?? TextosZona02d.t("historial.respuesta-no-legible"),
                    esError: true
                ) { Task { await historial.cargarTrabajo(id) } }
            case .listo:
                if let trabajo = historial.trabajoDetalle {
                    let referencia = trabajo.jobId ?? id
                    FilaClaveValor(TextosZona02d.t("harness.columna-estado"), PalabrasServicio.texto(trabajo.estado.rawValue))
                        .tooltipBrida(TextosZona02d.t("historial.referencia", referencia))
                    if let tipo = trabajo.tipo {
                        FilaClaveValor(TextosZona02d.t("plan-catalogo.tipo"), HistorialPresentacion.etiquetaTipo(tipo.rawValue))
                    }
                    if let progreso = trabajo.progreso, let total = progreso.total, let hechos = progreso.hechos {
                        FilaClaveValor(TextosZona02d.t("historial.progreso"), "\(FormatoNumeros.entero(hechos)) / \(FormatoNumeros.entero(total))")
                    } else if let progreso = trabajo.progreso, let unidad = progreso.unidad, !unidad.isEmpty {
                        FilaClaveValor(TextosZona02d.t("historial.progreso"), PalabrasServicio.unidad(unidad))
                    }
                    if trabajo.cancelable == true {
                        FilaClaveValor(TextosZona02d.t("historial.cancelable"), TextosZona02d.t("comun.si"))
                    }
                }
            default:
                EmptyView()
            }
            Button { historial.cerrarTrabajo() } label: { Text(TextosZona02d.t("comun.cerrar")) }
                .buttonStyle(.bridaSecundario)
        }
        .padding(.top, Estilo.espacioMicro)
    }

    // MARK: - Nota final

    private var notaPie: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            Text(TextosZona02d.t("historial.nota-deshacer"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Text(TextosZona02d.t("historial.nota-lectura"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Estilo.espacioMicro)
    }
}

private struct ConfirmacionDeshacerHistorialVista: View {
    @Environment(\.cerrarBrida) private var dismiss
    let solicitud: SolicitudDeshacerHistorial
    let ejecutando: Bool
    let confirmar: (ConfirmacionHumana) async -> Void

    private var preparacion: RespuestaReversionHistorial { solicitud.preparacion }
    private var esAutopiloto: Bool { solicitud.reversion.verbo == "autopiloto revertir" }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            Text(TextosZona02d.t("historial.deshacer-operacion-titulo")).font(Estilo.encabezado)
                .accessibilityAddTraits(.isHeader)
            Text(solicitud.entrada.titulo).font(Estilo.cuerpo)
            let contexto = [solicitud.entrada.fecha.map { FormatoNumeros.fecha(texto: $0) },
                            solicitud.entrada.objeto]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !contexto.isEmpty {
                Text(contexto).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }

            if let de = preparacion.de, let a = preparacion.a {
                FilaClaveValor(TextosZona02d.t("historial.cambio"), TextosZona02d.t("historial.cambio-valor", "\(de)", "\(a)"))
            } else if let motor = preparacion.motor {
                FilaClaveValor(TextosZona02d.t("comun.motor"), motor)
            } else if let modelo = preparacion.modeloId {
                FilaClaveValor(TextosZona02d.t("comun.modelo"), modelo)
            }
            if let operacion = preparacion.operacionId {
                FilaClaveValor(TextosZona02d.t("historial.operacion"), operacion)
            }
            if !preparacion.efectos.isEmpty || !preparacion.cambios.isEmpty {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02d.t("historial.efectos-previstos")).font(Estilo.mono(13))
                    ForEach(Array((preparacion.efectos + preparacion.cambios).enumerated()), id: \.offset) { _, efecto in
                        Text(TextosZona02d.t("historial.vineta", "\(efecto)")).font(Estilo.ayuda)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !preparacion.elementos.isEmpty {
                FilaClaveValor(TextosZona02d.t("historial.elementos"), FormatoNumeros.entero(preparacion.elementos.count))
            }
            if let bytes = preparacion.bytes {
                FilaClaveValor(TextosZona02d.t("historial.datos-por-restaurar"), FormatoNumeros.bytes(bytes))
            }
            if solicitud.entrada.tipo == "limpieza",
               let detalle = solicitud.entrada.detalle, !detalle.isEmpty {
                FilaClaveValor(TextosZona02d.t("historial.cotejo-limpieza"), detalle)
            }
            if !preparacion.noRestaurables.isEmpty {
                Text(TextosZona02d.cantidad(preparacion.noRestaurables.count,
                                                  uno: "historial.no-restaurables-uno",
                                                  varios: "historial.no-restaurables-otros"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            if esAutopiloto {
                Text(TextosZona02d.t("historial.autopiloto-sin-preparacion"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(TextosZona02d.t("historial.firma-huella"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button(TextosZona02d.t("comun.cancelar")) { dismiss() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(ejecutando)
                    .accessibilityLabel(TextosZona02d.t("historial.cancelar-reversion"))
                Spacer()
                Button(TextosZona02d.t("historial.deshacer")) {
                    Task {
                        await confirmar(.trasClicExplicito(
                            accion: solicitud.accionFirmable, huella: solicitud.huella))
                        dismiss()
                    }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(ejecutando)
                .accessibilityLabel(TextosZona02d.t("historial.confirmar-deshacer", "\(solicitud.entrada.titulo)"))
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: Estilo.anchoPanelMinimo, idealWidth: Estilo.anchoPanelIdeal)
        // Sin etiqueta en el contenedor: se propagaba a los dos botones. La hoja
        // ya se anuncia por `MarcoCapa` («Confirmar reversión»).
    }
}
