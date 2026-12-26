//
//  VistaBenchmarksMultimedia.swift — superficies `benchmark-multimedia` dentro de Benchmarks
//  y ficha de modelo.
//

import Charts
import GestorModelosCore
import SwiftUI

enum PestanaBenchmark: String, CaseIterable, Identifiable {
    case texto, imagen, video, audioVoz = "audio_voz", musica, tresD = "3d", embeddings, decision

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .texto: TextosZona02c.t("benchmark.pestana-texto")
        case .imagen: TextosZona02c.t("benchmark.pestana-imagen")
        case .video: TextosZona02c.t("benchmark.pestana-video")
        case .audioVoz: TextosZona02c.t("benchmark.pestana-voz")
        case .musica: TextosZona02c.t("benchmark.pestana-musica")
        case .tresD: "3D"
        case .embeddings: TextosZona02c.t("benchmark.pestana-embeddings")
        case .decision: TextosZona02c.t("benchmark.pestana-decision")
        }
    }

    /// Dónde se mide un modelo de esta modalidad; `nil` si Brida no tiene un benchmark para ella.
    static func para(clave: String?) -> PestanaBenchmark? {
        switch ModalidadBrida.desdeClave(clave) {
        case .texto, .codigo, .multimodal: .texto
        case .imagen: .imagen
        case .video: .video
        case .audioVoz, .audio: .audioVoz
        case .musica: .musica
        case .tresD: .tresD
        case .embeddings: .embeddings
        case .sfx, .vector, .otro: nil
        case nil: clave.flatMap { PestanaBenchmark(rawValue: $0.lowercased()) }
        }
    }

    var modalidadMultimedia: ModalidadBenchmarkMultimedia? {
        guard self != .texto else { return nil }
        return ModalidadBenchmarkMultimedia(rawValue: rawValue)
    }

    static var opciones: [(PestanaBenchmark, String)] {
        allCases.map { ($0, $0.titulo) }
    }
}

struct PanelBenchmarksMultimedia: View {
    let modalidad: ModalidadBenchmarkMultimedia
    let modeloFijado: String?

    @State private var almacen = AlmacenBenchmarksMultimedia()
    @State private var mostrandoConfirmacion = false

    init(modalidad: ModalidadBenchmarkMultimedia, modeloFijado: String? = nil) {
        self.modalidad = modalidad
        self.modeloFijado = modeloFijado
    }

    private var claveCarga: String { "\(modalidad.rawValue)|\(modeloFijado ?? "")" }
    private var modelos: [(String, String)] { almacen.modelosDisponibles.map { ($0, $0) } }
    private var motores: [(String, String)] { [("", TextosZona02c.t("benchmark.todos"))] + almacen.motoresDisponibles.map { ($0, $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            controles
            if let error = almacen.errorTexto {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoError)
                    Text(error).font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            preparacion
            trabajo
            if almacen.fase == .cargando && almacen.respuesta == nil {
                EstadoCargando(seccion: TextosZona02c.t("benchmark.cargando"), forma: .lineas)
            } else if almacen.seriesFiltradas.isEmpty {
                ContenedorBloque(titulo: TextosZona02c.t("benchmark.series-titulo", modalidad.titulo)) {
                    Text(TextosZona02c.t("benchmark.sin-series", modalidad.titulo.lowercased()))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(TextosZona02c.t("benchmark.series-totales", FormatoNumeros.entero(almacen.respuesta?.series.count ?? 0)))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    if almacen.respuesta?.truncado == true {
                        Text(TextosZona02c.t("benchmark.historial-limitado"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !almacen.motor.isEmpty {
                        Button(TextosZona02c.t("benchmark.quitar-filtro-motor")) { almacen.motor = "" }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02c.t("benchmark.mostrar-todas-series", modalidad.titulo))
                    }
                }
            } else {
                ForEach(almacen.seriesFiltradas) { serie in
                    tarjeta(serie)
                }
            }
            if almacen.fase == .cargando && almacen.respuesta != nil && modalidad.admiteMedicionEstandar {
                Text(TextosZona02c.t("benchmark.leyendo-plantillas"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            if modalidad == .tresD {
                Text(TextosZona02c.t("benchmark.3d-imagen"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .hojaBrida(isPresented: $mostrandoConfirmacion, titulo: TextosZona02c.t("benchmark.confirmar-hoja")) {
            ConfirmacionBenchmark(multimedia: almacen, cerrar: { mostrandoConfirmacion = false })
        }
        .task(id: claveCarga) {
            almacen.seleccionar(modalidad: modalidad, modeloFijado: modeloFijado)
            await almacen.cargar(modeloFijado: modeloFijado)
        }
        .onChange(of: almacen.modelo) { _, _ in almacen.motor = "" }
        .onDisappear { almacen.detenerObservador() }
    }

    private var controles: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                if modeloFijado == nil {
                    if !modelos.isEmpty {
                        MenuBrida(TextosZona02c.t("benchmark.modelo"), opciones: modelos, seleccion: $almacen.modelo,
                                  ajustaAlAncho: true)
                            .disabled(almacen.respuesta == nil)
                    } else {
                        Text(TextosZona02c.t("benchmark.modelo-sin-datos")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    MenuBrida(TextosZona02c.t("comun.motor"), opciones: motores, seleccion: $almacen.motor,
                              ajustaAlAncho: true)
                        .disabled(almacen.respuesta == nil)
                }
                Button {
                    Task { await almacen.cargar(modeloFijado: modeloFijado) }
                } label: { Text(TextosZona02c.t("comun.actualizar")) }
                    .buttonStyle(.bridaSecundario)
            }
            if modalidad.admiteMedicionEstandar {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Estilo.espacioControl) { controlesMedida }
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        HStack(spacing: Estilo.espacioControl) {
                            motorMedida
                            pasosMedida
                            resolucionMedida
                        }
                        HStack(spacing: Estilo.espacioControl) {
                            concurrenciaMedida
                            repeticionesMedida
                            botonMedir
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var controlesMedida: some View {
        if modeloFijado == nil { motorMedida }
        pasosMedida
        resolucionMedida
        concurrenciaMedida
        if modeloFijado == nil { repeticionesMedida }
        botonMedir
    }

    private var motorMedida: some View {
        MenuBrida(TextosZona02c.t("benchmark.motor-a-medir"),
                  opciones: [("", TextosZona02c.t("benchmark.automatico"))] + almacen.motoresMedicion,
                  seleccion: $almacen.motorMedicion)
            .disabled(!almacen.admiteMedir)
            .tooltipBrida(almacen.versionMedicion.map { TextosZona02c.t("benchmark.version-instalada", $0) }
                          ?? TextosZona02c.t("benchmark.plantilla-automatica"))
    }

    @ViewBuilder
    private var pasosMedida: some View {
        if !almacen.pasosDisponibles.isEmpty {
            MenuBrida(TextosZona02c.t("benchmark.pasos"),
                      opciones: almacen.pasosDisponibles.map { (String($0), String($0)) },
                      seleccion: Binding(
                        get: { almacen.pasos.map(String.init) ?? "" },
                        set: { almacen.pasos = Int($0) }
                      ))
                .disabled(!almacen.admiteMedir)
        }
    }

    @ViewBuilder
    private var resolucionMedida: some View {
        if !almacen.resolucionesDisponibles.isEmpty {
            MenuBrida(TextosZona02c.t("benchmark.resolucion"),
                      opciones: almacen.resolucionesDisponibles.map { ($0, $0) },
                      seleccion: Binding(
                        get: { almacen.resolucion ?? almacen.resolucionesDisponibles.first ?? "" },
                        set: { almacen.resolucion = $0 }
                      ))
                .disabled(!almacen.admiteMedir)
        }
    }

    private var concurrenciaMedida: some View {
        MenuBrida(TextosZona02c.t("benchmark.concurrencia"),
                  opciones: (1...4).map { (String($0), String($0)) },
                  seleccion: Binding(
                    get: { String(almacen.concurrencia) },
                    set: { almacen.concurrencia = Int($0) ?? 1 }
                  ))
            .disabled(!almacen.admiteMedir)
            .tooltipBrida(TextosZona02c.t("benchmark.tooltip-concurrencia"))
    }

    private var repeticionesMedida: some View {
        MenuBrida(TextosZona02c.t("benchmark.repeticiones"), opciones: (1...5).map { (String($0), String($0)) },
                  seleccion: Binding(
                    get: { String(almacen.repeticiones) },
                    set: { almacen.repeticiones = Int($0) ?? 2 }
                  ))
            .disabled(!almacen.admiteMedir)
    }

    private var botonMedir: some View {
        Button {
            Task {
                await almacen.preparar()
                if almacen.fase == .esperandoConfirmacion { mostrandoConfirmacion = true }
            }
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.rendimiento)
                Text(TextosZona02c.t("benchmark.medir"))
            }
        }
        .buttonStyle(.bridaPrimario)
        .disabled(!almacen.modeloPuedeMedirse || !almacen.admiteMedir)
        .tooltipBrida(ayudaMedir)
    }

    private var ayudaMedir: String {
        if !almacen.modeloPuedeMedirse { return TextosZona02c.t("benchmark.tooltip-medir-sin-plantilla") }
        return TextosZona02c.t(almacen.admiteMedir ? "benchmark.tooltip-medir-ok" : "benchmark.tooltip-medir-ocupado")
    }

    @ViewBuilder
    private var preparacion: some View {
        if almacen.fase == .esperandoConfirmacion, let respuesta = almacen.preparacion {
            ContenedorBloque(titulo: TextosZona02c.t("benchmark.antes-de-medir")) {
                FilaClaveValor(TextosZona02c.t("benchmark.modelo"), almacen.modelo, anchoClave: 120)
                FilaClaveValor(TextosZona02c.t("benchmark.modalidad"), modalidad.titulo, anchoClave: 120)
                FilaClaveValor(TextosZona02c.t("comun.motor"), Self.motorLegible(almacen), anchoClave: 120)
                if let pasos = almacen.pasos {
                    FilaClaveValor(TextosZona02c.t("benchmark.pasos"), String(pasos), anchoClave: 120)
                }
                if let resolucion = almacen.resolucion {
                    FilaClaveValor(TextosZona02c.t("benchmark.resolucion"), resolucion, anchoClave: 120)
                }
                FilaClaveValor(TextosZona02c.t("benchmark.concurrencia"), String(almacen.concurrencia), anchoClave: 120)
                FilaClaveValor(TextosZona02c.t("benchmark.repeticiones"), String(almacen.repeticiones), anchoClave: 120)
                ForEach(respuesta.efectos, id: \.self) { efecto in
                    Text("• \(efecto)").font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let huella = respuesta.confirmacion?.huella {
                    FilaClaveValor(TextosZona02c.t("benchmark.huella"), String(huella.prefix(16)) + "…", anchoClave: 120)
                        .seleccionBrida()
                }
                Button(TextosZona02c.t("benchmark.confirmar-y-medir")) { mostrandoConfirmacion = true }
                    .buttonStyle(.bridaPrimario)
            }
        }
    }

    @ViewBuilder
    private var trabajo: some View {
        if let trabajo = almacen.trabajo {
            ContenedorBloque(titulo: TextosZona02c.t("benchmark.trabajo-en-curso", PalabrasServicio.texto(trabajo.estado.rawValue))) {
                if let paso = trabajo.paso { FilaClaveValor(TextosZona02c.t("benchmark.fase"), PalabrasServicio.texto(paso), anchoClave: 90) }
                if let progreso = trabajo.progreso,
                   let hechos = progreso.hechos, let total = progreso.total, total > 0 {
                    FilaClaveValor(TextosZona02c.t("benchmark.progreso"), TextosZona02c.t("benchmark.progreso-valor", String(hechos), String(total), PalabrasServicio.unidad(progreso.unidad ?? "")), anchoClave: 90)
                }
                if trabajo.hijos.isEmpty {
                    Text(TextosZona02c.t("benchmark.esperando-hija"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                } else {
                    EtiquetaBrida(TextosZona02c.t("benchmark.generaciones-hijas"))
                    ForEach(trabajo.hijos) { hijo in
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            FilaClaveValor(PalabrasServicio.texto(hijo.estado.rawValue), hijo.paso.map { PalabrasServicio.texto($0) } ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 90)
                                .tooltipBrida(TextosZona02c.t("benchmark.referencia", hijo.id))
                            if hijo.cancelable {
                                Button(TextosZona02c.t("benchmark.cancelar-generacion")) {
                                    Task { await almacen.cancelarHijo(hijo.id) }
                                }
                                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                                .disabled(almacen.acciones.enVuelo(hijo.id))
                            }
                        }
                    }
                }
                if !trabajo.cancelable {
                    Text(TextosZona02c.t("benchmark.trabajo-no-cancela"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tooltipBrida(TextosZona02c.t("benchmark.referencia", trabajo.jobId))
        }
    }

    private func tarjeta(_ serie: SerieMedidaMultimedia) -> some View {
        let medidas = almacen.medidas(para: serie)
        let puntos = medidas.compactMap { medida -> PuntoBenchmarkMultimedia? in
            guard let valor = medida.valor(serie.metrica) else { return nil }
            return PuntoBenchmarkMultimedia(id: medida.id, indice: medidas.firstIndex(where: { $0.id == medida.id }) ?? 0,
                                            valor: valor)
        }
        return ContenedorBloque(titulo: TextosZona02c.t("benchmark.serie-titulo", String(serie.n), FormatoNumeros.plural(serie.n, TextosZona02c.t("benchmark.medida-una"), TextosZona02c.t("benchmark.medida-varias")))) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02c.t("benchmark.metrica-principal"), Self.nombreMetrica(serie.metrica), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("benchmark.unidad"), PalabrasServicio.unidad(serie.unidad), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("benchmark.mejor"), Self.sentido(serie.mejor), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("benchmark.mediana"), Self.valor(serie.mediana, unidad: serie.unidad), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("benchmark.minimo-maximo"),
                               TextosZona02c.t("benchmark.rango", Self.valor(serie.minimo, unidad: serie.unidad), Self.valor(serie.maximo, unidad: serie.unidad)),
                               anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("benchmark.clave"), serie.claveComparacion, anchoClave: 150)
                    .seleccionBrida()

                if puntos.isEmpty {
                    Text(TextosZona02c.t("benchmark.sin-puntos", FormatoNumeros.entero(serie.n), Self.nombreMetrica(serie.metrica)))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(TextosZona02c.t("benchmark.sin-puntos-accesible"))
                } else {
                    EtiquetaBrida(TextosZona02c.t("benchmark.metrica-por-medida", Self.nombreMetrica(serie.metrica)))
                    Chart(puntos) { punto in
                        if puntos.count > 1 {
                            LineMark(x: .value(TextosZona02c.t("benchmark.medida"), punto.indice), y: .value(PalabrasServicio.unidad(serie.unidad), punto.valor))
                                .foregroundStyle(Estilo.acento)
                        }
                        PointMark(x: .value(TextosZona02c.t("benchmark.medida"), punto.indice), y: .value(PalabrasServicio.unidad(serie.unidad), punto.valor))
                            .foregroundStyle(Estilo.acento)
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: min(5, puntos.count))) { marca in
                            AxisGridLine()
                            AxisValueLabel {
                                if let indice = marca.as(Int.self) { Text("\(indice + 1)").font(Estilo.procedencia) }
                            }
                        }
                    }
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { marca in
                            AxisGridLine()
                            AxisValueLabel {
                                if let valor = marca.as(Double.self) { Text(Self.numero(valor)).font(Estilo.procedencia) }
                            }
                        }
                    }
                    .frame(height: 150)
                    .reveladoPuntoP3(clave: "b26-\(serie.claveComparacion)", revelar: true)
                    .accessibilityLabel(TextosZona02c.t("benchmark.serie-accesible", FormatoNumeros.plural(serie.n, TextosZona02c.t("benchmark.medida-una"), TextosZona02c.t("benchmark.medida-varias")), Self.nombreMetrica(serie.metrica)))
                    .accessibilityChartDescriptor(DescriptorGraficaBrida(
                        titulo: TextosZona02c.t("benchmark.descriptor-titulo", Self.nombreMetrica(serie.metrica), serie.claveComparacion),
                        resumen: TextosZona02c.t("benchmark.descriptor-resumen", FormatoNumeros.plural(serie.n, TextosZona02c.t("benchmark.medida-una"), TextosZona02c.t("benchmark.medida-varias")), Self.valor(serie.mediana, unidad: serie.unidad), Self.sentido(serie.mejor)),
                        ejeX: TextosZona02c.t("benchmark.eje-numero-medida"),
                        ejeY: Self.nombreMetrica(serie.metrica),
                        unidadY: PalabrasServicio.unidad(serie.unidad),
                        series: [SerieGraficaAccesible(
                            nombre: Self.nombreMetrica(serie.metrica),
                            continua: puntos.count > 1,
                            puntos: puntos.map {
                                PuntoGraficaAccesible(
                                    x: Double($0.indice + 1),
                                    y: $0.valor,
                                    etiqueta: TextosZona02c.t("benchmark.punto-etiqueta", String($0.indice + 1), Self.valor($0.valor, unidad: serie.unidad))
                                )
                            }
                        )]
                    ))
                }

                condiciones(serie.condiciones)

                ForEach(medidas) { medida in
                    detalleMedida(medida, metricas: almacen.respuesta?.metricasPorModalidad[modalidad.rawValue] ?? [])
                }
            }
        }
    }

    private func condiciones(_ condiciones: CondicionesMedidaMultimedia) -> some View {
        let vista = PresentacionSeries.condiciones(condiciones)
        return VStack(alignment: .leading, spacing: 2) {
            EtiquetaBrida(TextosZona02c.t("benchmark.condiciones"))
            if vista.informadas.isEmpty {
                Text(TextosZona02c.t("benchmark.sin-condiciones"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(vista.informadas, id: \.titulo) { campo in
                    FilaClaveValor(campo.titulo, campo.texto, anchoClave: 150)
                }
            }
            // Las listas vacías publicadas llegan como «Ninguno» y ya son un
            // dato: solo se pliegan los campos que la fuente no informó.
            if !vista.sinDato.isEmpty {
                DesplegableBrida(TextosZona02c.t("benchmark.sin-dato-campos", String(vista.sinDato.count))) {
                    Text(vista.sinDato.joined(separator: " · "))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func detalleMedida(_ medida: MedidaBenchmarkMultimedia, metricas: [String]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            FilaClaveValor(TextosZona02c.t("benchmark.medida"), FormatoNumeros.fecha(texto: medida.fecha), anchoClave: 150)
            FilaClaveValor(TextosZona02c.t("benchmark.cache"), Self.datosCache(medida.cache), anchoClave: 150)
            FilaClaveValor(TextosZona02c.t("benchmark.estado-termico"), medida.estadoTermico?.textoLegible ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 150)
            ForEach(metricas, id: \.self) { metrica in
                if let valor = medida.valor(metrica) {
                    FilaClaveValor(Self.nombreMetrica(metrica),
                                   "\(Self.numero(valor)) \(PalabrasServicio.unidad(almacen.respuesta?.unidades[metrica]?.unidad ?? ""))",
                                   anchoClave: 150)
                } else {
                    FilaClaveValor(Self.nombreMetrica(metrica), TextosZona02c.t("benchmark.no-medido"), anchoClave: 150)
                        .disabled(true)
                }
            }
        }
        .tooltipBrida(TextosZona02c.t("benchmark.referencia", medida.jobId ?? medida.id))
    }

    private static func datosCache(_ valores: [String: ValorBenchmarkJSON]) -> String {
        let partes = [
            valores["modelo_en_memoria"].map { TextosZona02c.t("benchmark.cache-modelo-en-memoria", $0.textoLegible) },
            valores["carga_s"].map { TextosZona02c.t("benchmark.cache-carga", $0.textoLegible) }
        ].compactMap { $0 }
        return partes.isEmpty ? TextosZona02c.t("comun.sin-dato") : partes.joined(separator: " · ")
    }

    private static func nombreMetrica(_ metrica: String) -> String {
        let nombres = [
            "segundos_por_imagen": TextosZona02c.t("benchmark.metrica-segundos-por-imagen"),
            "imagenes_por_s": TextosZona02c.t("benchmark.metrica-imagenes-por-s"),
            "segundos_por_paso": TextosZona02c.t("benchmark.metrica-segundos-por-paso"),
            "segundos_por_segundo_de_video": TextosZona02c.t("benchmark.metrica-segundos-por-segundo-de-video"),
            "fotogramas_por_s": TextosZona02c.t("benchmark.metrica-fotogramas-por-s"),
            "rtf": TextosZona02c.t("benchmark.metrica-rtf"),
            "veces_tiempo_real": TextosZona02c.t("benchmark.metrica-veces-tiempo-real"),
            "duracion_audio_s": TextosZona02c.t("benchmark.metrica-duracion-audio-s"),
            "latencia_s": TextosZona02c.t("benchmark.metrica-latencia-s"),
            "generacion_s": TextosZona02c.t("benchmark.metrica-generacion-s"),
            "total_s": TextosZona02c.t("benchmark.metrica-total-s"),
            "carga_s": TextosZona02c.t("benchmark.metrica-carga-s"),
            "memoria_pico_gib": TextosZona02c.t("benchmark.metrica-memoria-pico-gib"),
            "artefacto_bytes": TextosZona02c.t("benchmark.metrica-artefacto-bytes"),
            "gaussianos": TextosZona02c.t("benchmark.metrica-gaussianos"),
            "elementos_por_s": TextosZona02c.t("benchmark.metrica-elementos-por-s"),
            "tokens_por_s": TextosZona02c.t("benchmark.metrica-tokens-por-s"),
            "latencia_p50_ms": TextosZona02c.t("benchmark.metrica-latencia-p50-ms"),
            "latencia_p95_ms": TextosZona02c.t("benchmark.metrica-latencia-p95-ms"),
            "acierto": TextosZona02c.t("benchmark.metrica-acierto")
        ]
        return nombres[metrica] ?? metrica.replacingOccurrences(of: "_", with: " ")
    }

    private static func sentido(_ mejor: String?) -> String {
        switch mejor {
        case "menor": TextosZona02c.t("benchmark.menor-es-mejor")
        case "mayor": TextosZona02c.t("benchmark.mayor-es-mejor")
        default: TextosZona02c.t("benchmark.sin-direccion")
        }
    }

    private static func valor(_ valor: Double?, unidad: String) -> String {
        guard let valor else { return TextosZona02c.t("benchmark.no-medido") }
        return "\(numero(valor)) \(PalabrasServicio.unidad(unidad))"
    }

    private static func numero(_ valor: Double) -> String {
        FormatoNumeros.decimal(valor, fraccion: 0...3)
    }

    static func motorLegible(_ almacen: AlmacenBenchmarksMultimedia) -> String {
        guard !almacen.motorMedicion.isEmpty else { return TextosZona02c.t("benchmark.automatico") }
        return almacen.versionMedicion.map { "\(almacen.motorMedicion) · \($0)" }
            ?? almacen.motorMedicion
    }
}

private struct PuntoBenchmarkMultimedia: Identifiable {
    let id: String
    let indice: Int
    let valor: Double
}

/// Separa las condiciones publicadas de las ausentes. Un array vacío publicado
/// por `benchmark-multimedia` se conserva como «Ninguno»; un campo sin valor se
/// pliega para que la ficha no sea una pared de «Sin dato» a 900 ni a 1440 pt.
enum PresentacionSeries {
    struct Campo: Equatable, Sendable {
        let titulo: String
        let texto: String
    }

    static var campos: [(String, String)] {
        [
            (TextosZona02c.t("benchmark.campo.motor"), "motor"),
            (TextosZona02c.t("benchmark.campo.version-motor"), "motor_version"),
            (TextosZona02c.t("benchmark.campo.modelo"), "modelo"),
            (TextosZona02c.t("benchmark.campo.chip"), "chip"),
            (TextosZona02c.t("benchmark.campo.ram-gib"), "ram_gib"),
            (TextosZona02c.t("benchmark.campo.macos"), "macos"),
            (TextosZona02c.t("benchmark.campo.revision"), "revision"),
            (TextosZona02c.t("benchmark.campo.cuantizacion"), "cuantizacion"),
            (TextosZona02c.t("benchmark.campo.resolucion"), "resolucion"),
            (TextosZona02c.t("benchmark.campo.duracion-s"), "duracion_s"),
            (TextosZona02c.t("benchmark.campo.fotogramas"), "fotogramas"),
            (TextosZona02c.t("benchmark.campo.pasos"), "pasos"),
            (TextosZona02c.t("benchmark.campo.lote"), "lote"),
            (TextosZona02c.t("benchmark.campo.lora"), "loras"),
            (TextosZona02c.t("benchmark.campo.componentes"), "componentes"),
            (TextosZona02c.t("benchmark.campo.familia"), "familia"),
            (TextosZona02c.t("benchmark.campo.plantilla"), "plantilla"),
            (TextosZona02c.t("benchmark.campo.modo"), "modo"),
            (TextosZona02c.t("benchmark.campo.casos"), "casos"),
            (TextosZona02c.t("benchmark.campo.datos-prueba"), "fixture")
        ]
    }

    static func condiciones(
        _ condiciones: CondicionesMedidaMultimedia
    ) -> (informadas: [Campo], sinDato: [String]) {
        var informadas: [Campo] = []
        var sinDato: [String] = []
        for (titulo, clave) in campos {
            if let texto = condiciones.texto(clave) {
                informadas.append(Campo(titulo: titulo, texto: texto))
            } else {
                sinDato.append(titulo)
            }
        }
        return (informadas, sinDato)
    }
}
