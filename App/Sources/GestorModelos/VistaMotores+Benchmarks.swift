//
//  VistaMotores+Benchmarks.swift — pantalla `benchmark-ejecutar` dentro de
//  Motores
//
//  Nunca se lanza un benchmark por abrir la vista ni por prepararlo. La
//  preparación entrega la huella y la previsión; la ejecución exige que la
//  persona confirme esa huella. El trabajo se observa solo mientras está
//  activo. Resultados, historial y comparador usan lo que publica el backend.
//

import Charts
import GestorModelosCore
import SwiftUI

/// Métricas con identidad propia en el historial. Nunca se presenta una cifra
/// suelta de tok/s: se dice qué mide, en qué unidad, con qué modo y perfil.
enum MetricaHistorialBenchmark: CaseIterable, Sendable {
    case lecturaPrompt, generacion, primerToken, memoria, carga

    var titulo: String {
        switch self {
        case .lecturaPrompt: return TextosZona02d.t("uso.resumen.lectura-prompt")
        case .generacion: return TextosZona02d.t("uso.resumen.generacion")
        case .primerToken: return TextosZona02d.t("uso.resumen.primer-token")
        case .memoria: return TextosZona02d.t("estudio.musica.memoria-pico")
        case .carga: return TextosZona02d.t("motores.benchmarks.carga-temporal")
        }
    }

    var unidad: String {
        switch self {
        case .lecturaPrompt, .generacion: return "tok/s"
        case .primerToken, .carga: return "s"
        case .memoria: return "GB"
        }
    }

    var claveBackend: String {
        switch self {
        case .lecturaPrompt: "prefill"
        case .generacion: "decode"
        case .primerToken: "ttft"
        case .memoria: "memoria"
        case .carga: "carga"
        }
    }

    func valor(_ ejecucion: EjecucionBenchmark) -> Double? {
        switch self {
        case .lecturaPrompt: return ejecucion.resultado?.prefillTokS
        case .generacion: return ejecucion.resultado?.decodeTokS
        case .primerToken: return ejecucion.resultado?.ttftS
        case .memoria: return ejecucion.resultado?.memoriaGib
        case .carga: return ejecucion.resultado?.cargaS
        }
    }
}

/// Una fila del historial ya no es una ejecución anónima: es una métrica
/// concreta de esa ejecución, con su modo (caché) y perfil declarados.
struct FilaMetricaHistorial: Identifiable, Sendable {
    let metrica: MetricaHistorialBenchmark
    let jobId: String
    let modelo: String
    let valor: Double?
    let solicitada: Bool
    let registrada: Bool
    let modo: String
    let perfil: String
    let contexto: Int?
    let revision: String?
    let cuantizacion: String?
    let longitudesPrompt: [Int]?
    let profundidadesGeneracion: [Int]?
    let equipo: String
    let concurrencia: String

    var id: String { "\(jobId)-\(metrica.titulo)" }
}

struct VistaBenchmarks: View {
    @Environment(AlmacenApp.self) private var app
    @Environment(EstadoSecciones.self) private var secciones
    @State private var almacen = AlmacenBenchmarks.compartido
    @Binding private var pestana: PestanaBenchmark
    /// Modelo pedido desde «Enviar a… › Benchmark». Se aplica una vez, cuando
    /// el catálogo de texto ya lo contiene; un modelo sin motor de texto no
    /// se inventa.
    private let modeloInicial: String?
    @State private var mostrandoConfirmacion = false
    @State private var mostrandoComparador = false
    @State private var tarjetaBenchmark: DatosTarjetaCompartible?
    @State private var aplicadoInicial = false

    init(pestana: Binding<PestanaBenchmark>, modeloInicial: String? = nil) {
        _pestana = pestana
        self.modeloInicial = modeloInicial
    }

    private var modelos: [(String, String)] { almacen.modelos.map { ($0, Self.nombreModelo($0, en: app)) } }
    private var motores: [(String, String)] { almacen.motores.map { ($0, PresentacionEvento.motorPresentado($0) ?? $0) } }

    /// El inventario y el catálogo de motores llegan de forma asíncrona: el
    /// `.task` puede correr antes de que existan. Recargar es idempotente y no
    /// lanza ningún benchmark.
    private func recargarCatalogo() {
        almacen.cargarCatalogo(
            modelos: app.inventario.valor ?? [],
            motores: app.motoresCatalogo.valor?.motores ?? []
        )
        if !aplicadoInicial {
            // Prioridad: el modelo pedido por el envío o el argumento de captura;
            // después, el que dejó «Deshacer» para devolver el estado anterior.
            let pedido = modeloInicial.flatMap { almacen.modelos.contains($0) ? $0 : nil }
            let compartido = EstadoMotoresCompartido.compartido.benchmarkModelo
            let candidato = pedido ?? (almacen.modelos.contains(compartido) ? compartido : nil)
            if let candidato {
                almacen.modelo = candidato
                almacen.ajustarMotor()
                aplicadoInicial = true
            }
        }
        aplicarSemillasBenchmark()
    }

    private func aplicarSemillasBenchmark(_ modo: String? = nil) {
#if !BRIDA_SIN_CAPTURAS
        guard pestana == .texto else { return }
        let modoCaptura = modo ?? ArgumentosCaptura.benchmark()
        SemillaCapturaBenchmarks.aplicar(modoCaptura, en: almacen)
        SemillaCapturaBarra.aplicarComparacionBenchmark(almacen)
#else
        _ = modo
#endif
    }

    var body: some View {
        ContenedorSeccion {
            ScrollView(.horizontal) {
                SelectorBrida(opciones: PestanaBenchmark.opciones, seleccion: $pestana,
                              etiquetaAccesible: TextosZona02d.t("motores.benchmarks.modalidad-etiqueta"))
                    .fixedSize()
            }
            .barrasBrida()
        } contenido: {
            if let modalidad = pestana.modalidadMultimedia {
                PanelBenchmarksMultimedia(modalidad: modalidad)
            } else if almacen.modelos.isEmpty {
                // Vacío de modelos: no hay nada que medir; enlaza a Inventario.
                EstadoSinDatos(
                    titulo: TextosZona02d.t("motores.benchmarks.vacio-titulo"),
                    causa: TextosZona02d.t("motores.benchmarks.vacio-causa"),
                    esError: false, accion: TextosZona02d.t("comun.ir-a-inventario")) {
                    if let destino = Seccion.todasPorId["inventario"] { secciones.seleccionar(destino) }
                }
                .padding(.horizontal, Estilo.espacioMargen)
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    medir
                    if let error = almacen.errorTexto {
                        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                            aviso(error, esError: true)
                            if almacen.fase == .error {
                                Button(TextosZona02d.t("motores.benchmarks.preparar-de-nuevo")) { Task { await almacen.preparar() } }
                                    .buttonStyle(.bridaSecundario)
                            }
                        }
                    }
                    trabajoVista
                    resultadoVista
                    DesplegableBrida(TextosZona02d.t("motores.benchmarks.opciones")) {
                        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                            ConfiguracionBenchmarkTexto(almacen: almacen)
                            bloquePrevision
                        }
                        .padding(.top, Estilo.espacioControl)
                    }
                    DesplegableBrida(tituloHistorial, abierto: ArgumentosCaptura.benchmark() == "historial") {
                        historialVista.padding(.top, Estilo.espacioControl)
                    }
                }
            }
            DesplegableBrida(TextosZona02d.t("motores.benchmarks.trabajos")) {
                HistorialTrabajosBenchmark(almacen: almacen).padding(.top, Estilo.espacioControl)
            }
        }
        .hojaBrida(isPresented: $mostrandoConfirmacion, titulo: TextosZona02d.t("motores.benchmarks.confirmar-titulo")) {
            ConfirmacionBenchmark(almacen: almacen, cerrar: { mostrandoConfirmacion = false })
        }
        .hojaBrida(isPresented: $mostrandoComparador, titulo: TextosZona02d.t("motores.benchmarks.comparar-ejecuciones")) {
            ComparadorBenchmarks(almacen: almacen)
        }
        .hojaBrida(item: $tarjetaBenchmark, titulo: TextosZona02d.t("motores.benchmarks.tarjeta-titulo"),
                   anchoMaximo: CompositorTarjetaBenchmark.anchoHoja) { datos in
            CompositorTarjetaBenchmark(datos: datos) { tarjetaBenchmark = nil }
        }
        .task(id: pestana) {
            await almacen.cargarHistorial()
            guard pestana == .texto else { return }
            recargarCatalogo()
            let modo = ArgumentosCaptura.benchmark()
            aplicarSemillasBenchmark(modo)
            if modo == "confirmacion" { mostrandoConfirmacion = true }
            if modo == "comparador" || ArgumentosCaptura.valor("p4b")?.hasPrefix("benchmark-") == true {
                mostrandoComparador = true
            }
        }
        .onChange(of: pestana) { _, nueva in
            if nueva == .texto { almacen.alAparecer() } else { almacen.detenerObservador() }
        }
        .onChange(of: app.inventario.valor) { _, _ in recargarCatalogo() }
        .onChange(of: app.motoresCatalogo.valor) { _, _ in recargarCatalogo() }
        .onChange(of: almacen.modelo, initial: true) { _, nuevo in
            EstadoMotoresCompartido.compartido.benchmarkModelo = nuevo
            almacen.ajustarMotor()
        }
        // «Deshacer» devuelve el modelo anterior en la misma superficie abierta.
        .onChange(of: EstadoMotoresCompartido.compartido.benchmarkModelo) { _, nuevo in
            EstadoMotoresCompartido.cambioSeleccionBenchmark(nuevo, en: almacen)
        }
        .presencia(en: almacen.presencia, alAparecer: { if pestana == .texto { almacen.alAparecer() } },
                   alIrse: { almacen.detenerObservador() })
    }

    // MARK: - Medir

    private var tituloHistorial: String {
        TextosZona02d.t("motores.benchmarks.historial-cuenta", FormatoNumeros.entero(almacen.historial?.ejecuciones.count ?? 0))
    }

    /// La última medida de verdad: la de esta sesión o la más reciente del historial.
    static func ultima(resultado: EjecucionBenchmark?, historial: [EjecucionBenchmark]) -> EjecucionBenchmark? {
        if let resultado, !resultado.fueAplazada, resultado.resultado != nil { return resultado }
        return historial.filter { $0.resultado != nil && !$0.fueAplazada }
            .max { ($0.fecha ?? "") < ($1.fecha ?? "") }
    }

    private func preparar() {
        Task {
            await almacen.preparar()
            if almacen.fase == .esperandoConfirmacion { mostrandoConfirmacion = true }
        }
    }

    /// Lo primero que se ve: cuánto rinde lo último que se midió y un botón para medir otra vez.
    private var medir: some View {
        let ultima = Self.ultima(resultado: almacen.resultado, historial: almacen.historial?.ejecuciones ?? [])
        let ocupado = almacen.fase == .preparando || almacen.fase == .ejecutando
        return PanelBrida {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if let ultima {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(Self.nombreModelo(ultima.modelo, en: app))
                            .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(TextosZona02d.t("motores.benchmarks.ultima-medida",
                                             PresentacionEvento.motorPresentado(ultima.motor) ?? ultima.motor,
                                             Self.fechaResultado(ultima)))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    RejillaFilasIguales(minimo: 150, espacio: Estilo.espacioTarjeta) {
                        ForEach([MetricaHistorialBenchmark.generacion, .lecturaPrompt, .primerToken, .memoria], id: \.self) { metrica in
                            CifraMedida(etiqueta: metrica.titulo,
                                        cifra: Self.valorMetricas(ultima, clave: metrica.claveBackend))
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(TextosZona02d.t("motores.benchmarks.nada-medido"))
                            .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                        Text(TextosZona02d.t("motores.benchmarks.sin-medidas-ayuda"))
                            .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ReglaBrida()
                FlujoBrida(espacio: Estilo.espacioControl) {
                    MenuBrida(TextosZona02d.t("comun.modelo"), opciones: modelos, seleccion: $almacen.modelo)
                        .disabled(ocupado)
                    MenuBrida(TextosZona02d.t("comun.motor"), opciones: motores, seleccion: $almacen.motor)
                        .disabled(ocupado)
                    Button(action: preparar) {
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(.rendimiento)
                            Text(TextosZona02d.t(ocupado ? "motores.benchmarks.midiendo" : "motores.benchmarks.medir"))
                        }
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(ocupado || almacen.modelo.isEmpty || almacen.motor.isEmpty || almacen.medidas.isEmpty)
                    .accessibilityHint(TextosZona02d.t("motores.benchmarks.medir-ayuda"))
                }
                Text(TextosZona02d.t("motores.benchmarks.medir-ayuda"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var bloquePrevision: some View {
        if let estimada = almacen.preparacion?.prevision {
            ContenedorBloque(titulo: TextosZona02d.t("motores.benchmarks.prevision")) { prevision(estimada) }
        }
    }

    @ViewBuilder
    private func prevision(_ prevision: PrevisionBenchmark) -> some View {
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.duracion-estimada"),
                           prevision.duracionEstimadaS.map { FormatoNumeros.segundos($0) } ?? TextosZona02d.t("comun.sin-dato"),
                           anchoClave: 160)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.memoria-estimada"),
                           prevision.memoriaEstimadaGib.map { FormatoNumeros.gib($0) } ?? TextosZona02d.t("comun.sin-dato"),
                           anchoClave: 160)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.carga-temporal"), prevision.necesitaCarga == true ? TextosZona02d.t("comun.si") : TextosZona02d.t("comun.no"), anchoClave: 160)
            Text(TextosZona02d.t("motores.benchmarks.prevision-ayuda"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let procedencia = prevision.procedencia?.memoria {
                Text(TextosZona02d.t("motores.benchmarks.origen-estimacion", "\(Self.origenLegible(procedencia))")).font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
    }

    // MARK: - Trabajo

    @ViewBuilder
    private var trabajoVista: some View {
        if let job = almacen.trabajo {
            ContenedorBloque(titulo: TextosZona02d.t("motores.benchmarks.trabajo-en-curso")) {
                HStack(alignment: .center, spacing: Estilo.espacioControl) {
                    OrbesPensamiento(activo: true)
                    FilaClaveValor(TextosZona02d.t("motores.benchmarks.fase"), Self.estadoLegible(job.estado.rawValue), anchoClave: 110)
                }
                if let hechos = job.progreso?.hechos, let total = job.progreso?.total, total > 0 {
                    FilaClaveValor(TextosZona02d.t("historial.progreso"),
                                   TextosZona02d.t("x.recuento", FormatoNumeros.entero(hechos), "\(total) \(PalabrasServicio.unidad(job.progreso?.unidad ?? ""))"),
                                   anchoClave: 110)
                } else {
                    FilaClaveValor(TextosZona02d.t("historial.progreso"), TextosZona02d.t("motores.benchmarks.sin-porcentaje"), anchoClave: 110)
                }
                FilaClaveValor(TextosZona02d.t("comun.motor"), PresentacionEvento.motorPresentado(almacen.motor) ?? almacen.motor, anchoClave: 110)
                if job.cancelable {
                    Button {
                        Task { await almacen.cancelar() }
                    } label: { Text(TextosZona02d.t("comun.cancelar")) }
                    .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                    .disabled(almacen.acciones.enVuelo(job.jobId))
                }
            }
        }
    }

    // MARK: - Resultado

    @ViewBuilder
    private var resultadoVista: some View {
        if let motivo = aplazadoActual {
            // Un aplazamiento nunca se presenta como «hecho».
            aviso(TextosZona02d.t("motores.benchmarks.aplazado", "\(motivo)"), esError: false)
        } else if almacen.fase == .cancelado {
            aviso(TextosZona02d.t("motores.benchmarks.cancelado"), esError: false)
        } else if let resultado = almacen.resultado, !resultado.fueAplazada {
            // La térmica viaja con el resultado, no solo en la banda.
            let termica = app.condiciones.salud.termica.anotacionResultado
            // Las cifras ya están arriba, en la última medida: aquí queda el detalle.
            DesplegableBrida(termica.map {
                TextosZona02d.t("motores.benchmarks.resultado-con-termica", Self.fechaResultado(resultado), $0)
            } ?? TextosZona02d.t("motores.benchmarks.resultado-titulo", Self.fechaResultado(resultado))) {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    HStack {
                        Spacer(minLength: 0)
                        Button(TextosZona02d.t("motores.benchmarks.generar-tarjeta")) {
                            tarjetaBenchmark = DatosTarjetaCompartible(ejecucion: resultado)
                        }
                        .buttonStyle(.bridaSecundario)
                    }
                    DesplegableBrida(TextosZona02d.t("motores.benchmarks.condiciones")) { condicionesDelResultado(resultado) }
                    if (resultado.resultado?.prefillPorLongitud ?? [:]).isEmpty {
                        Text(TextosZona02d.t("motores.benchmarks.sin-lectura-longitud"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    } else {
                        graficaPrefill(resultado)
                    }
                }
                .padding(.top, Estilo.espacioControl)
                .tooltipBrida(TextosZona02d.t("historial.referencia", "\(resultado.jobId)"))
            }
        }
    }

    /// El motivo de aplazamiento del trabajo en curso tiene prioridad sobre
    /// cualquier resultado anterior; también se reconoce una ejecución del
    /// historial que el backend terminó aplazada.
    private var aplazadoActual: String? {
        if let vigente = almacen.aplazadoTexto { return vigente }
        if let trabajo = almacen.trabajo, trabajo.fueAplazado { return trabajo.aplazado }
        if let motivo = almacen.resultado?.aplazado?.motivo,
           !motivo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return motivo
        }
        return nil
    }

    /// Cada resultado guarda motor, versión, cuantización, caché y térmica.
    @ViewBuilder
    private func condicionesDelResultado(_ ejecucion: EjecucionBenchmark) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            FilaClaveValor(TextosZona02d.t("comun.motor"), ejecucion.motor.isEmpty ? TextosZona02d.t("comun.sin-dato") : ejecucion.motor, anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("plan-catalogo.version"), Self.versionHistorial(ejecucion), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("comun.revision"), Self.textoOpcional(ejecucion.revision), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("comun.cuantizacion"), Self.cuantizacionHistorial(ejecucion), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("capacidad.contexto"), ejecucion.contexto.map(FormatoNumeros.contexto) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.perfil"), Self.perfilHistorial(ejecucion), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.equipo"), Self.equipoHistorial(ejecucion), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.concurrencia"), Self.concurrenciaHistorial(ejecucion), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.medidas-pedidas"), Self.medidasLegibles(ejecucion.medidasPedidas), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.medidas-registradas"),
                           ejecucion.medidasRegistradas.isEmpty
                           ? TextosZona02d.t("motores.benchmarks.ninguna") : Self.medidasLegibles(ejecucion.medidasRegistradas), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.longitudes-prompt"),
                           ejecucion.medidasPedidas.contains("prefill")
                           ? Self.longitudesLegibles(ejecucion.longitudesPrompt) : TextosZona02d.t("motores.benchmarks.no-aplicable"),
                           anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.profundidades-generacion"),
                           ejecucion.medidasPedidas.contains("decode")
                           ? Self.longitudesLegibles(ejecucion.profundidadesGeneracion) : TextosZona02d.t("motores.benchmarks.no-aplicable"),
                           anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.cache"), Self.modoHistorial(ejecucion), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.benchmarks.termica"), Self.termicaHistorial(ejecucion), anchoClave: 132)
            if let duracion = ejecucion.duracionS {
                FilaClaveValor(TextosZona02d.t("comun.duracion"), FormatoNumeros.segundos(duracion), anchoClave: 132)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("motores.benchmarks.condiciones-medicion"))
    }

    /// Versión del motor declarada por la ejecución; sin dato si no llegó.
    static func versionHistorial(_ ejecucion: EjecucionBenchmark) -> String {
        guard let version = ejecucion.version, !version.isEmpty else { return TextosZona02d.t("comun.sin-dato") }
        return version
    }

    static func cuantizacionHistorial(_ ejecucion: EjecucionBenchmark) -> String {
        guard let cuantizacion = ejecucion.cuantizacion, !cuantizacion.isEmpty else { return TextosZona02d.t("comun.sin-dato") }
        return cuantizacion
    }

    /// Chip, RAM y macOS en una sola línea: el contexto de hardware de la
    /// medición sin convertir el resultado en una pared de campos.
    static func equipoHistorial(_ ejecucion: EjecucionBenchmark) -> String {
        let chip = ejecucion.chip.flatMap { $0.isEmpty ? nil : $0 } ?? TextosZona02d.t("piezas.sin-dato", "chip")
        let ram = ejecucion.ramGib.map(FormatoNumeros.gib) ?? TextosZona02d.t("piezas.sin-dato", "RAM")
        let macos = ejecucion.macos.flatMap { $0.isEmpty ? nil : TextosZona02d.t("motores.benchmarks.macos-version", $0) }
            ?? TextosZona02d.t("piezas.sin-dato", "macOS")
        if ejecucion.chip == nil && ejecucion.ramGib == nil && ejecucion.macos == nil { return TextosZona02d.t("comun.sin-dato") }
        return "\(chip) · \(ram) · \(macos)"
    }

    static func concurrenciaHistorial(_ ejecucion: EjecucionBenchmark) -> String {
        guard let concurrente = ejecucion.concurrente else { return TextosZona02d.t("comun.sin-dato") }
        return concurrente ? TextosZona02d.t("motores.benchmarks.concurrencia-si") : TextosZona02d.t("comun.no")
    }

    /// «inicio normal · fin normal»; sin inventar cuando el backend no lo guardó.
    static func termicaHistorial(_ ejecucion: EjecucionBenchmark) -> String {
        guard let termica = ejecucion.estadoTermico else { return TextosZona02d.t("comun.sin-dato") }
        let inicio = Self.nivelTermico(termica.inicio)
        let fin = Self.nivelTermico(termica.fin)
        if inicio == nil && fin == nil { return TextosZona02d.t("comun.sin-dato") }
        let sinDato = TextosZona02d.t("comun.sin-dato-minuscula")
        return TextosZona02d.t("motores.benchmarks.termica-resumen", inicio ?? sinDato, fin ?? sinDato)
    }

    private static func nivelTermico(_ nivel: NivelTermicoBenchmark?) -> String? {
        guard let texto = nivel?.nivel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !texto.isEmpty else { return nil }
        return EstadoTermico(texto: texto).etiqueta.lowercased()
    }

    /// `2026-12-01 14:50:32` → `01/12/26 14:50`, con el formateador común.
    static func fechaResultado(_ ejecucion: EjecucionBenchmark, locale: Locale = IdiomaApp.localeActiva) -> String {
        FormatoNumeros.fecha(texto: ejecucion.fecha, locale: locale)
    }

    /// Modo de medición declarado por el backend en `cache`. Si no llegó, se
    /// dice «modo sin dato» en vez de inventar «caliente» o «frío».
    static func modoHistorial(_ ejecucion: EjecucionBenchmark) -> String {
        guard let cache = ejecucion.cache, !cache.isEmpty else { return TextosZona02d.t("motores.benchmarks.modo-sin-dato") }
        return cache == "mixta" ? TextosZona02d.t("motores.benchmarks.cache-mixta") : PalabrasServicio.texto(cache)
    }

    static func perfilHistorial(_ ejecucion: EjecucionBenchmark) -> String {
        guard let perfil = ejecucion.perfil, !perfil.isEmpty else { return TextosZona02d.t("comun.sin-dato") }
        return perfilLegible(perfil)
    }

    static func perfilLegible(_ perfil: String) -> String {
        switch perfil.lowercased() {
        case "rapido": TextosZona02d.t("motores.benchmarks.perfil-rapido")
        case "completo": TextosZona02d.t("motores.benchmarks.perfil-completo")
        default: perfil
        }
    }

    private static func textoOpcional(_ valor: String?) -> String {
        guard let valor, !valor.isEmpty else { return TextosZona02d.t("comun.sin-dato") }
        return valor
    }

    static func longitudesLegibles(_ valores: [Int]?) -> String {
        guard let valores else { return TextosZona02d.t("comun.sin-dato") }
        guard !valores.isEmpty else { return TextosZona02d.t("motores.benchmarks.no-aplicable") }
        return valores.sorted().map(etiquetaLongitud).joined(separator: ", ")
    }

    static func valorMetricas(_ ejecucion: EjecucionBenchmark, clave: String) -> String {
        guard ejecucion.medidasPedidas.contains(clave) else { return TextosZona02d.t("motores.benchmarks.no-aplicable") }
        let valor: Double?
        switch clave {
        case "ttft": valor = ejecucion.resultado?.ttftS
        case "prefill": valor = ejecucion.resultado?.prefillTokS
        case "decode": valor = ejecucion.resultado?.decodeTokS
        case "memoria": valor = ejecucion.resultado?.memoriaGib
        default: return TextosZona02d.t("comun.sin-dato")
        }
        guard ejecucion.medidasRegistradas.contains(clave) || valor != nil else { return TextosZona02d.t("motores.benchmarks.no-medido") }
        switch clave {
        case "ttft": return segundos(valor)
        case "prefill", "decode": return tokSCompacto(valor)
        case "memoria": return gib(valor)
        default: return TextosZona02d.t("comun.sin-dato")
        }
    }

    /// Agrupa por métrica en orden fijo; dentro, conserva el orden del historial.
    static func filasPorMetrica(_ ejecuciones: [EjecucionBenchmark]) ->
        [(metrica: MetricaHistorialBenchmark, filas: [FilaMetricaHistorial])] {
        MetricaHistorialBenchmark.allCases.map { metrica in
            let filas = ejecuciones.map { ejecucion in
                FilaMetricaHistorial(metrica: metrica, jobId: ejecucion.jobId,
                                     modelo: ejecucion.modelo, valor: metrica.valor(ejecucion),
                                     solicitada: metrica.claveBackend == "carga"
                                         || ejecucion.medidasPedidas.contains(metrica.claveBackend),
                                     registrada: metrica.claveBackend == "carga"
                                         ? ejecucion.resultado?.cargaS != nil
                                         : ejecucion.medidasRegistradas.contains(metrica.claveBackend)
                                             || metrica.valor(ejecucion) != nil,
                                     modo: modoHistorial(ejecucion), perfil: perfilHistorial(ejecucion),
                                     contexto: ejecucion.contexto, revision: ejecucion.revision,
                                     cuantizacion: ejecucion.cuantizacion,
                                     longitudesPrompt: ejecucion.longitudesPrompt,
                                     profundidadesGeneracion: ejecucion.profundidadesGeneracion,
                                     equipo: equipoHistorial(ejecucion),
                                     concurrencia: concurrenciaHistorial(ejecucion))
            }
            return (metrica, filas)
        }
    }

    static func textoMetrica(_ fila: FilaMetricaHistorial) -> String {
        guard fila.solicitada else { return TextosZona02d.t("motores.benchmarks.no-aplicable") }
        guard fila.registrada else { return TextosZona02d.t("motores.benchmarks.no-medido") }
        switch fila.metrica {
        case .lecturaPrompt, .generacion: return tokSCompacto(fila.valor)
        case .primerToken: return segundos(fila.valor)
        case .memoria: return gib(fila.valor)
        case .carga: return segundos(fila.valor)
        }
    }

    private func graficaPrefill(_ ejecucion: EjecucionBenchmark) -> some View {
        let puntos = (ejecucion.resultado?.prefillPorLongitud ?? [:])
            .compactMap { longitud, valor -> PuntoPrefill? in
                guard let longitud = Int(longitud) else { return nil }
                return PuntoPrefill(etiqueta: Self.etiquetaLongitud(longitud),
                                    longitud: longitud, valor: valor)
            }
            .sorted { $0.longitud < $1.longitud }
        let resumen = TextosAccesibilidadBrida.resumenGraficoPrefill(
            puntos.map { ($0.etiqueta, $0.valor) }
        )
        let descriptor = DescriptorGraficaBrida(
            titulo: TextosZona02d.t("motores.benchmarks.lectura-longitud"),
            resumen: resumen,
            ejeX: TextosZona02d.t("motores.benchmarks.longitud"),
            ejeY: TextosZona02d.t("voz.velocidad"),
            unidadY: "tok/s",
            series: [
                SerieGraficaAccesible(
                    nombre: TextosZona02d.t("motores.benchmarks.lectura-prompt-nombre"),
                    continua: false,
                    puntos: puntos.enumerated().map { indice, punto in
                        PuntoGraficaAccesible(
                            x: Double(indice + 1),
                            y: punto.valor,
                            etiqueta: TextosZona02d.t("voz.texto-2", punto.etiqueta, FormatoNumeros.tokS(punto.valor)),
                            categoriaX: punto.etiqueta
                        )
                    }
                )
            ],
            categoriasX: puntos.map(\.etiqueta)
        )
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("motores.benchmarks.lectura-longitud-tokens"))
                .accessibilityAddTraits(.isHeader)
            Chart(puntos) { punto in
                BarMark(
                    x: .value(TextosZona02d.t("motores.benchmarks.longitud"), punto.etiqueta),
                    y: .value("tokens/s", punto.valor)
                )
                .foregroundStyle(Estilo.acento)
                .accessibilityLabel(punto.etiqueta)
                .accessibilityValue(FormatoNumeros.tokS(punto.valor))
                .annotation(position: .top, spacing: 4) {
                    Text(Self.compacto(punto.valor))
                        .font(Estilo.mono(11))
                        .foregroundStyle(Estilo.textoEnfasis)
                }
            }
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { marca in
                    AxisGridLine()
                    AxisValueLabel {
                        if let valor = marca.as(Double.self) {
                            Text(Self.compacto(valor)).font(Estilo.procedencia)
                        }
                    }
                }
            }
            .frame(height: 170)
            .accessibilityLabel(TextosZona02d.t("motores.benchmarks.lectura-longitud"))
            .accessibilityChartDescriptor(descriptor)
        }
    }

    // MARK: - Historial

    private var historialVista: some View {
        Group {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioControl) {
                MenuBrida(TextosZona02d.t("comun.modelo"),
                          opciones: [("", TextosZona02d.t("x.filtro.todos"))] + Array(Set((almacen.historial?.ejecuciones ?? []).map(\.modelo)))
                            .sorted().map { ($0, Self.nombreModelo($0, en: app)) },
                          seleccion: $almacen.filtroModelo)
                MenuBrida(TextosZona02d.t("comun.motor"),
                          opciones: [("", TextosZona02d.t("x.filtro.todos"))] + Array(Set((almacen.historial?.ejecuciones ?? []).map(\.motor)))
                            .sorted().map { ($0, $0) },
                          seleccion: $almacen.filtroMotor)
            }
            if let nota = almacen.historial?.notaCache {
                Text(Self.notaCacheLegible(nota)).font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                mostrandoComparador = true
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.vistaLista)
                    Text(TextosZona02d.t("motores.benchmarks.comparar-cuenta", "\(almacen.seleccionados.count)"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(almacen.seleccionados.count < 2)
            .tooltipBrida(almacen.seleccionados.count < 2
                          ? TextosZona02d.t("motores.benchmarks.necesita-dos")
                          : TextosZona02d.t("motores.benchmarks.compara-seleccionadas"))
            if almacen.ejecucionesFiltradas.isEmpty {
                Text(TextosZona02d.t("motores.benchmarks.sin-ejecuciones"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            } else {
                ForEach(Array(almacen.gruposPorVersion.enumerated()), id: \.offset) { _, grupo in
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            EtiquetaBrida(TextosZona02d.t("plan-catalogo.version"))
                            Text(grupo.clave)
                                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Text(TextosZona02d.cantidad(grupo.ejecuciones.count,
                                                        uno: "motores.benchmarks.ejecucion-uno",
                                                        varios: "motores.benchmarks.ejecucion-otros"))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        }
                        ForEach(Self.filasPorMetrica(grupo.ejecuciones), id: \.metrica) { metricaGrupo in
                            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                                EtiquetaBrida(TextosZona02d.t("modalidad.texto", "\(metricaGrupo.metrica.titulo)", "\(metricaGrupo.metrica.unidad)"))
                                ForEach(metricaGrupo.filas) { fila in
                                    FilaHistorialMetrica(
                                        fila: fila,
                                        nombre: Self.nombreModelo(fila.modelo, en: app),
                                        estado: grupo.ejecuciones.first { $0.jobId == fila.jobId }?.estado ?? "",
                                        fecha: grupo.ejecuciones.first { $0.jobId == fila.jobId }?.fecha,
                                        seleccionada: almacen.seleccionados.contains(fila.jobId)
                                    ) {
                                        almacen.alternarSeleccion(fila.jobId)
                                    }
                                    ReglaBrida()
                                }
                            }
                        }
                    }
                }
            }
            }
        }
        .destinoDesplazamiento("historial")
    }

    struct FilaHistorialMetrica: View {
        let fila: FilaMetricaHistorial
        let nombre: String
        let estado: String
        let fecha: String?
        let seleccionada: Bool
        let alternar: () -> Void

        private var datosTecnicos: String {
            [
                fila.jobId,
                fecha,
                fila.revision.map { TextosZona02d.t("motores.benchmarks.revision-valor", "\($0)") },
                fila.cuantizacion.map { TextosZona02d.t("motores.benchmarks.cuantizacion-valor", "\($0)") },
                TextosZona02d.t("motores.benchmarks.equipo-valor", "\(fila.equipo)"),
                TextosZona02d.t("motores.benchmarks.concurrencia-valor", "\(fila.concurrencia)"),
                TextosZona02d.t("motores.benchmarks.prompt-valor", "\(VistaBenchmarks.longitudesLegibles(fila.longitudesPrompt))"),
                TextosZona02d.t("motores.benchmarks.generacion-valor", "\(VistaBenchmarks.longitudesLegibles(fila.profundidadesGeneracion))")
            ].compactMap { $0 }.joined(separator: " · ")
        }

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Button(action: alternar) {
                    HStack(spacing: 4) {
                        IconoPixel(seleccionada ? .aplicado : .masResultados)
                            .foregroundStyle(seleccionada ? Estilo.acento : Estilo.textoSecundario)
                        Text(seleccionada ? TextosZona02d.t("motores.benchmarks.en-comparacion") : TextosZona02d.t("ficha-catalogo.comparar"))
                            .font(Estilo.mono(11))
                            .foregroundStyle(seleccionada ? Estilo.acento : Estilo.textoSecundario)
                    }
                    .padding(.horizontal, Estilo.espacioControl).frame(height: Estilo.altoControl)
                    .cajaBrida()
                }
                .buttonStyle(EstiloBotonPlanoBrida())
                .accessibilityLabel(TextosZona02d.t(
                    "voz.texto-2",
                    TextosZona02d.t(seleccionada ? "motores.benchmarks.quitar-comparacion" : "motores.benchmarks.anadir-comparacion"),
                    nombre))
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(nombre).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        .lineLimit(1).tooltipBrida(nombre)
                        .frame(width: Estilo.anchoColumnaNombre, alignment: .leading)
                    Text(fila.metrica.titulo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .frame(width: Estilo.anchoColumnaMetrica, alignment: .leading)
                    Text(VistaBenchmarks.textoMetrica(fila))
                        .font(Estilo.mono(12)).monospacedDigit()
                        .foregroundStyle(fila.valor == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
                        .frame(width: Estilo.anchoColumnaCifra, alignment: .trailing)
                    Text(TextosZona02d.t("motores.benchmarks.modo-perfil-contexto", fila.modo, fila.perfil,
                                         fila.contexto.map(VistaBenchmarks.etiquetaLongitud)
                                             ?? TextosZona02d.t("comun.sin-dato-minuscula")))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if !estado.isEmpty { InsigniaBrida(VistaBenchmarks.estadoLegible(estado), tono: .neutro) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02d.t("motores.benchmarks.fila-accesible", "\(fila.metrica.titulo)", "\(nombre)", "\(VistaBenchmarks.textoMetrica(fila))", "\(fila.modo)", "\(fila.perfil)"))
                .accessibilityHint(datosTecnicos)
            }
            // La ayuda emergente cubre la fila entera; VoiceOver la oye solo en el resumen, no en el botón.
            .accessibilityElement(children: .contain)
            .tooltipBrida(datosTecnicos)
        }
    }

    /// Efectos del backend en lenguaje claro, sin cambiar el DTO.
    static func efectosLegibles(_ efectos: [String]) -> [String] {
        efectos.map { efecto in
            if efecto.localizedCaseInsensitiveContains("medidas.jsonl") {
                return TextosZona02d.t("motores.benchmarks.efecto-guarda")
            }
            if FrasesServicio.compartidas.empieza(efecto, por: "se aplaza") {
                return TextosZona02d.t("motores.benchmarks.efecto-aplaza")
            }
            return efecto
        }
    }

    /// «medida:30» → «medida del 01/12/26 14:50», venga en el idioma que venga.
    static func origenLegible(_ texto: String) -> String {
        guard let dia = FrasesServicio.compartidas.valores(de: "medida del {1}", en: texto)?.first,
              let fecha = FormatoNumeros.parsearFecha(dia.trimmingCharacters(in: .whitespaces))
        else { return texto }
        return TextosZona02d.t("motores.benchmarks.medida-del", FormatoNumeros.fecha(fecha))
    }

    static func nombreModelo(_ id: String, en app: AlmacenApp) -> String {
        app.nombreVisibleModelo(id) ?? id
    }

    /// Estado de un trabajo del historial con su etiqueta visible del idioma activo.
    static func estadoLegible(_ estado: String) -> String {
        switch estado {
        case "aceptado": return TextosZona02d.t("motores.benchmarks.fase-aceptado")
        case "ejecutando": return TextosZona02d.t("motores.benchmarks.fase-ejecutando")
        case "completado": return TextosZona02d.t("estudio.musica.completado")
        case "fallido": return TextosZona02d.t("motores.pruebas.estado-fallido")
        case "cancelando": return TextosZona02d.t("estudio.musica.cancelando")
        case "cancelado": return TextosZona02d.t("estudio.musica.cancelado")
        case "error": return TextosZona02d.t("comun.error")
        default: return estado
        }
    }

    static func medidasLegibles(_ medidas: [String]) -> String {
        let nombres = ["ttft": TextosZona02d.t("motores.benchmarks.medida-ttft"), "prefill": TextosZona02d.t("motores.benchmarks.medida-prefill"),
                       "decode": TextosZona02d.t("motores.benchmarks.medida-decode"), "memoria": TextosZona02d.t("motores.benchmarks.medida-memoria")]
        let texto = medidas.map { nombres[$0.lowercased()] ?? $0 }.joined(separator: ", ")
        return texto.isEmpty ? TextosZona02d.t("motores.benchmarks.sin-medidas") : texto
    }

    static func notaCacheLegible(_ nota: String) -> String {
        guard nota == "mixta" || FrasesServicio.compartidas.empieza(nota, por: "cache «mixta»") else { return nota }
        return TextosZona02d.t("motores.benchmarks.cache-mixta-nota")
    }

    static func etiquetaLongitud(_ tokens: Int) -> String {
        if tokens >= 1_048_576, tokens % 1_048_576 == 0 { return "\(tokens / 1_048_576)M" }
        if tokens >= 1024, tokens % 1024 == 0 { return "\(tokens / 1024)K" }
        if tokens >= 1000, tokens % 1000 == 0 { return "\(tokens / 1000)K" }
        return FormatoNumeros.entero(tokens)
    }

    static func compacto(_ valor: Double, locale: Locale = IdiomaApp.localeActiva) -> String {
        let magnitud = abs(valor)
        if magnitud >= 1_000_000 {
            return FormatoNumeros.decimal(valor / 1_000_000, fraccion: 0...1, locale: locale) + " M"
        }
        if magnitud >= 1000 {
            return FormatoNumeros.decimal(valor / 1000, fraccion: 0...1, locale: locale) + " K"
        }
        return FormatoNumeros.decimal(valor, fraccion: 0...0, locale: locale)
    }

    fileprivate static func tokSCompacto(_ valor: Double?) -> String {
        guard let valor else { return TextosZona02d.t("comun.sin-dato") }
        return compacto(valor) + " tok/s"
    }

    private func aviso(_ texto: String, esError: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(esError ? .error : .aviso)
                .foregroundStyle(esError ? Estilo.estadoError : Estilo.estadoTrabajando)
            Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    fileprivate static func segundos(_ valor: Double?) -> String {
        valor.map(FormatoNumeros.segundos) ?? TextosZona02d.t("comun.sin-dato")
    }

    fileprivate static func tokS(_ valor: Double?) -> String {
        valor.map { compacto($0) + " tok/s" } ?? TextosZona02d.t("comun.sin-dato")
    }

    fileprivate static func gib(_ valor: Double?) -> String {
        valor.map(FormatoNumeros.gib) ?? TextosZona02d.t("comun.sin-dato")
    }

    static func modalidadLegible(_ valor: String?) -> String {
        switch valor {
        case "audio_voz": return TextosZona02d.t("comun.voz")
        case "3d": return TextosZona02d.t("comun.3d")
        case "texto": return TextosZona02d.t("comun.texto")
        case "imagen": return TextosZona02d.t("comun.imagen")
        case "video": return TextosZona02d.t("comun.video")
        case "musica": return TextosZona02d.t("comun.musica")
        case "embeddings": return TextosZona02d.t("comun.embeddings")
        case "decision": return TextosZona02d.t("comun.decision")
        case let valor?: return valor
        case nil: return TextosZona02d.t("entrada.sin-modalidad")
        }
    }

    static func tono(_ estado: String) -> InsigniaBrida.Tono {
        switch estado {
        case "completado": return .activo
        case "fallido", "error": return .error
        case "cancelado": return .desconocido
        default: return .trabajando
        }
    }
}

// MARK: - Piezas compartidas

struct ContenedorBloque<Contenido: View>: View {
    let titulo: String
    @ViewBuilder let contenido: Contenido

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(titulo)
                .accessibilityAddTraits(.isHeader)
            contenido
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PuntoPrefill: Identifiable {
    let id = UUID()
    let etiqueta: String
    let longitud: Int
    let valor: Double
}

/// Una cifra de la última medida con su nombre debajo, sin caja: ya está dentro de un panel.
private struct CifraMedida: View {
    let etiqueta: String
    let cifra: String

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(cifra)
                .font(Estilo.cifraTarjeta)
                .foregroundStyle(Estilo.texto)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .tooltipBrida(cifra)
            Text(etiqueta)
                .font(Estilo.pieCifra)
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
                .tooltipBrida(etiqueta)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// El historial no se queda en las medidas de texto. Lista los jobs de todas
/// las modalidades con su estado, incluidos fallidos y cancelados.
private struct HistorialTrabajosBenchmark: View {
    @Bindable var almacen: AlmacenBenchmarks

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                MenuBrida(TextosZona02d.t("modalidad.modalidad"),
                          opciones: [("", TextosZona02d.t("x.filtro.todas"))] + almacen.modalidadesTrabajo.map {
                              ($0, VistaBenchmarks.modalidadLegible($0))
                          },
                          seleccion: $almacen.filtroModalidadTrabajo)
                MenuBrida(TextosZona02d.t("harness.columna-estado"),
                          opciones: [("", TextosZona02d.t("x.filtro.todos"))] + almacen.estadosTrabajo.map {
                              ($0, VistaBenchmarks.estadoLegible($0))
                          },
                          seleccion: $almacen.filtroEstadoTrabajo)
                Spacer(minLength: 0)
                Text(TextosZona02d.cantidad(almacen.trabajosFiltrados.count,
                                            uno: "motores.benchmarks.trabajo-uno",
                                            varios: "motores.benchmarks.trabajo-otros"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            if let historial = almacen.historial,
               almacen.filtroModalidadTrabajo.isEmpty, almacen.filtroEstadoTrabajo.isEmpty,
               historial.totalTrabajos > historial.trabajos.count {
                Text(TextosZona02d.t("motores.benchmarks.mas-recientes", "\(historial.trabajos.count)", "\(historial.totalTrabajos)"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            if almacen.trabajosFiltrados.isEmpty {
                Text(TextosZona02d.t("motores.benchmarks.sin-trabajos"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            } else {
                ForEach(almacen.trabajosFiltrados) { trabajo in
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            InsigniaBrida(VistaBenchmarks.estadoLegible(trabajo.estado), tono: VistaBenchmarks.tono(trabajo.estado))
                            Text(VistaBenchmarks.modalidadLegible(trabajo.modalidad))
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            Text(trabajo.modelo ?? TextosZona02d.t("motores.benchmarks.sin-modelo"))
                                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                                .lineLimit(1).tooltipBrida(trabajo.modelo ?? "")
                            Text(trabajo.motor ?? "")
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(FormatoNumeros.fecha(texto: trabajo.fecha))
                                .font(Estilo.mono(11)).monospacedDigit()
                                .foregroundStyle(Estilo.textoSecundario)
                        }
                        if let paso = trabajo.paso, !paso.isEmpty {
                            Text(paso).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        }
                        if trabajo.hijos > 0 {
                            Text(TextosZona02d.cantidad(trabajo.hijos,
                                                        uno: "motores.benchmarks.generacion-interna-uno",
                                                        varios: "motores.benchmarks.generaciones-internas-otros"))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        }
                        if let motivo = trabajo.aplazado, !motivo.isEmpty {
                            Text(TextosZona02d.t("motores.benchmarks.aplazado", "\(motivo)")).font(Estilo.procedencia)
                                .foregroundStyle(Estilo.estadoTrabajando)
                        }
                        if case let .fallo(_, mensaje) = trabajo.error, !mensaje.isEmpty {
                            Text(mensaje).font(Estilo.procedencia).foregroundStyle(Estilo.estadoError)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tooltipBrida(TextosZona02d.t("historial.referencia", "\(trabajo.jobId)"))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(TextosZona02d.t("piezas.texto", VistaBenchmarks.modalidadLegible(trabajo.modalidad),
                                                         VistaBenchmarks.estadoLegible(trabajo.estado),
                                                         trabajo.modelo ?? TextosZona02d.t("motores.benchmarks.sin-modelo")))
                    ReglaBrida()
                }
            }
        }
        .destinoDesplazamiento("trabajos-benchmark")
    }

}

struct ConfirmacionBenchmark: View {
    private let almacenTexto: AlmacenBenchmarks?
    private let almacenMultimedia: AlmacenBenchmarksMultimedia?
    let cerrar: () -> Void

    init(almacen: AlmacenBenchmarks, cerrar: @escaping () -> Void) {
        almacenTexto = almacen
        almacenMultimedia = nil
        self.cerrar = cerrar
    }

    init(multimedia: AlmacenBenchmarksMultimedia, cerrar: @escaping () -> Void) {
        almacenTexto = nil
        almacenMultimedia = multimedia
        self.cerrar = cerrar
    }

    var body: some View {
        let efectos = almacenMultimedia?.preparacion?.efectos
            ?? almacenTexto?.preparacion?.efectos ?? []
        let huella = almacenMultimedia?.preparacion?.confirmacion?.huella
            ?? almacenTexto?.preparacion?.confirmacion?.huella
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02d.t("motores.benchmarks.confirma-carga")).font(Estilo.encabezado)
            ForEach(VistaBenchmarks.efectosLegibles(efectos), id: \.self) { efecto in
                Text(TextosZona02d.t("historial.vineta", efecto)).font(Estilo.descripcion)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let texto = almacenTexto {
                FilaClaveValor(TextosZona02d.t("comun.modelo"), texto.modelo.isEmpty ? TextosZona02d.t("comun.sin-dato") : texto.modelo, anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("comun.motor"), texto.motor.isEmpty ? TextosZona02d.t("comun.sin-dato") : texto.motor, anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("motores.benchmarks.medidas"), VistaBenchmarks.medidasLegibles(texto.medidas), anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("motores.benchmarks.perfil"), VistaBenchmarks.perfilLegible(texto.perfil), anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("capacidad.contexto"), texto.contexto.map(FormatoNumeros.contexto) ?? TextosZona02d.t("motores.benchmarks.del-catalogo"),
                               anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("motores.benchmarks.concurrencia"), texto.concurrente ? TextosZona02d.t("comun.si") : TextosZona02d.t("comun.no"), anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("comun.prompt"), VistaBenchmarks.longitudesLegibles(texto.longitudesPrompt), anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("uso.resumen.generacion"), texto.medidas.contains("decode")
                               ? VistaBenchmarks.longitudesLegibles(texto.profundidadesGeneracion) : TextosZona02d.t("motores.benchmarks.no-aplicable"),
                               anchoClave: 100)
                if let memoria = texto.preparacion?.prevision?.memoriaEstimadaGib {
                    FilaClaveValor(TextosZona02d.t("capacidad.memoria-prevista"), FormatoNumeros.gib(memoria), anchoClave: 100)
                }
            }
            if let multimedia = almacenMultimedia {
                FilaClaveValor(TextosZona02d.t("modalidad.modalidad"), multimedia.modalidad.titulo, anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("comun.modelo"), multimedia.modelo.isEmpty ? TextosZona02d.t("comun.sin-dato") : multimedia.modelo, anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("comun.motor"), PanelBenchmarksMultimedia.motorLegible(multimedia), anchoClave: 100)
                if let pasos = multimedia.pasos {
                    FilaClaveValor(TextosZona02d.t("estudio.musica.pasos"), String(pasos), anchoClave: 100)
                }
                if let resolucion = multimedia.resolucion {
                    FilaClaveValor(TextosZona02d.t("motores.benchmarks.resolucion"), resolucion, anchoClave: 100)
                }
                FilaClaveValor(TextosZona02d.t("motores.benchmarks.concurrencia"), String(multimedia.concurrencia), anchoClave: 100)
                FilaClaveValor(TextosZona02d.t("motores.benchmarks.repeticiones"), String(multimedia.repeticiones), anchoClave: 100)
            }
            if let huella {
                FilaClaveValor(TextosZona02d.t("motores.benchmarks.huella"), String(huella.prefix(16)) + "…", anchoClave: 60)
                    .seleccionBrida()
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("comun.cancelar"), action: cerrar).buttonStyle(.bridaSecundario)
                Button(TextosZona02d.t("motores.benchmarks.ejecutar")) {
                    cerrar()
                    guard let huella else { return }
                    if let almacenMultimedia {
                        Task { await almacenMultimedia.confirmar(confirmacion: .trasClicExplicito(
                            accion: AccionFirmableBrida.benchmarkMultimediaEjecutar.rawValue, huella: huella
                        )) }
                    } else if let almacenTexto {
                        Task { await almacenTexto.confirmar(confirmacion: .trasClicExplicito(
                            accion: AccionFirmableBrida.benchmarkEjecutar.rawValue, huella: huella
                        )) }
                    }
                }
                .buttonStyle(.bridaPrimario)
            }
        }
        .padding(Estilo.espacioGrupo)
    }
}

/// Dos ejecuciones de versiones o cuantizaciones distintas no forman una sola
/// serie sin advertencia. Vive fuera de la vista para poder probarse.
enum ComparacionVersionesBenchmark {
    static func versionesDistintas(_ ejecuciones: [EjecucionBenchmark]) -> Bool {
        Set(ejecuciones.map(\.claveVersion)).count > 1
    }
}

private struct ComparadorBenchmarks: View {
    let almacen: AlmacenBenchmarks

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02d.t("motores.benchmarks.comparar-rango")).font(Estilo.encabezado)
            let comparadas = almacen.comparadas
            if ComparacionVersionesBenchmark.versionesDistintas(comparadas) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                    Text(TextosZona02d.t("motores.benchmarks.versiones-distintas"))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            let comparacion = ResultadoComparacion.evaluar(comparadas)
            ExportacionBenchmarkVista(ejecuciones: comparadas, comparacion: comparacion)
            if comparadas.isEmpty {
                Text(TextosZona02d.t("motores.benchmarks.selecciona-ejecuciones"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            } else {
                graficaBarras(comparadas)
                tablaAccesible(comparadas)
            }
        }
        .padding(Estilo.espacioGrupo)
    }

    /// Dos ejecuciones de versiones o cuantizaciones distintas no forman una
    /// sola serie sin advertencia.
    static func versionesDistintas(_ ejecuciones: [EjecucionBenchmark]) -> Bool {
        ComparacionVersionesBenchmark.versionesDistintas(ejecuciones)
    }

    static func etiqueta(_ indice: Int) -> String {
        TextosZona02d.t("motores.benchmarks.ejecucion-numero", "\(indice + 1)")
    }

    private struct FilaComparacion: Identifiable {
        let id: String
        let indice: Int
        let ejecucion: EjecucionBenchmark
    }

    private static func filas(_ ejecuciones: [EjecucionBenchmark]) -> [FilaComparacion] {
        ejecuciones.enumerated().map {
            FilaComparacion(id: $0.element.id, indice: $0.offset, ejecucion: $0.element)
        }
    }

    private struct SerieComparacion: Identifiable {
        let id: String
        let etiqueta: String
        let resultado: ResultadoBenchmark?
    }

    private struct DatoMetrica: Identifiable {
        let id: String
        let serie: String
        let valor: Double
    }

    private func graficaBarras(_ ejecuciones: [EjecucionBenchmark]) -> some View {
        let series = ejecuciones.enumerated().map {
            SerieComparacion(id: $0.element.id, etiqueta: Self.etiqueta($0.offset),
                             resultado: $0.element.resultado)
        }
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Self.graficaMetrica(TextosZona02d.t("motores.benchmarks.primer-token-segundos"), series: series) { $0?.ttftS }
            Self.graficaMetrica(TextosZona02d.t("motores.benchmarks.generacion-toks"), series: series) { $0?.decodeTokS }
            Self.graficaMetrica(TextosZona02d.t("motores.benchmarks.memoria-gib"), series: series) { $0?.memoriaGib }
        }
    }

    /// Cada magnitud lleva su propia escala: segundos, token/s y GiB en un eje
    /// común no son comparables. Un valor ausente no se convierte en cero.
    private static func graficaMetrica(
        _ titulo: String,
        series: [SerieComparacion],
        metrica: (ResultadoBenchmark?) -> Double?
    ) -> some View {
        let datos = series.compactMap { serie -> DatoMetrica? in
            guard let numero = metrica(serie.resultado) else { return nil }
            return DatoMetrica(id: "\(serie.id)-\(titulo)", serie: serie.etiqueta, valor: numero)
        }
        let unidad = titulo.contains("tok/s") ? "tok/s" : (titulo.contains("GB") ? "GB" : "s")
        let resumen = TextosAccesibilidadBrida.resumenGraficoComparacion(
            titulo: titulo,
            puntos: datos.map { ($0.serie, $0.valor) },
            unidad: unidad
        )
        let descriptor = DescriptorGraficaBrida(
            titulo: titulo,
            resumen: resumen,
            ejeX: TextosZona02d.t("motores.benchmarks.ejecucion"),
            ejeY: titulo,
            unidadY: unidad,
            series: [
                SerieGraficaAccesible(
                    nombre: titulo,
                    continua: false,
                    puntos: datos.enumerated().map { indice, dato in
                        PuntoGraficaAccesible(
                            x: Double(indice + 1),
                            y: dato.valor,
                            etiqueta: "\(dato.serie): \(FormatoNumeros.decimal(dato.valor, fraccion: 0...2)) \(unidad)",
                            categoriaX: dato.serie
                        )
                    }
                )
            ],
            categoriasX: datos.map(\.serie)
        )
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(titulo)
                .accessibilityAddTraits(.isHeader)
            if datos.isEmpty {
                Text(TextosZona02d.t("motores.benchmarks.sin-dato-metrica"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Chart(datos) { dato in
                    BarMark(x: .value(TextosZona02d.t("motores.benchmarks.ejecucion"), dato.serie), y: .value(titulo, dato.valor))
                        .foregroundStyle(by: .value(TextosZona02d.t("motores.benchmarks.ejecucion"), dato.serie))
                        .accessibilityLabel(dato.serie)
                        .accessibilityValue("\(FormatoNumeros.decimal(dato.valor, fraccion: 0...2)) \(unidad)")
                }
                .chartLegend(.hidden)
                .frame(height: 90)
                .accessibilityLabel(titulo)
                .accessibilityChartDescriptor(descriptor)
            }
        }
    }

    private func tablaAccesible(_ ejecuciones: [EjecucionBenchmark]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("motores.benchmarks.valores"))
            ForEach(Self.filas(ejecuciones)) { fila in
                FilaClaveValor(Self.etiqueta(fila.indice),
                               TextosZona02d.t("motores.benchmarks.comparacion-valores",
                                               VistaBenchmarks.segundos(fila.ejecucion.resultado?.ttftS),
                                               VistaBenchmarks.tokS(fila.ejecucion.resultado?.decodeTokS),
                                               VistaBenchmarks.gib(fila.ejecucion.resultado?.memoriaGib)),
                               anchoClave: 76)
                    .tooltipBrida(TextosZona02d.t("historial.referencia", "\(fila.ejecucion.jobId)"))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("motores.benchmarks.valores-comparadas"))
    }
}
