//
//  VistaMotores.swift — lista de motores, curvas, instalación y caché
//
//  Todos los datos llegan por el Runner: catálogo de motores, curvas de
//  `medidas` y agregados de uso. La instalación se propone, se confirma por
//  huella y se observa solo mientras el trabajo sigue activo. Sin sondeo en
//  reposo. El título lo dibuja el armazón; aquí solo subtítulo y lectura.
//

import GestorModelosCore
import SwiftUI

enum ModoVistaMotores: String, CaseIterable, Hashable, Sendable {
    case lista, runtimes, nodos, curvas, benchmarks, pruebasPesadas, servidores, novedades

    var titulo: String {
        switch self {
        case .lista: TextosZona02d.t("semantica.ambito.catalogo")
        case .runtimes: TextosZona02d.t("motores.vista-runtimes")
        case .nodos: TextosZona02d.t("motores.vista-nodos")
        case .curvas: TextosZona02d.t("motores.vista-curvas")
        case .benchmarks: TextosZona02d.t("motores.vista-benchmarks")
        case .pruebasPesadas: TextosZona02d.t("motores.vista-pruebas-pesadas")
        case .servidores: TextosZona02d.t("motores.vista-servidores")
        case .novedades: TextosZona02d.t("motores.vista-novedades")
        }
    }
}

enum SeleccionPestanaMotores: Equatable {
    case vista(ModoVistaMotores)
    case benchmark(PestanaBenchmark)

    init?(rawValue: String) {
        if let vista = ModoVistaMotores(rawValue: rawValue) {
            self = .vista(vista)
            return
        }
        guard rawValue.hasPrefix("benchmark_"),
              let modalidad = PestanaBenchmark(rawValue: String(rawValue.dropFirst("benchmark_".count)))
        else { return nil }
        self = .benchmark(modalidad)
    }
}

struct VistaMotores: View {
    @Environment(AlmacenApp.self) private var almacen
    @Environment(EstadoSecciones.self) private var secciones
    @State private var instalacion = AlmacenInstalacionMotor()
    @State var servicios = AlmacenServicios()
    @State private var pruebasPesadas = AlmacenPruebasPesadas()
    /// Lo instalado con su versión, canal y autorización, por elemento.
    @State var actualizaciones = AlmacenActualizacionesElemento()
    @State private var descubrirAbierto = false
    @State private var mostrandoInstalacion = false
    @State private var modo: ModoVistaMotores = .lista
    @State private var modalidadBenchmark: PestanaBenchmark = .texto
    @State private var consultaFicha: String?
    /// Filtro sobre las modalidades que `motores` declara para cada motor.
    @State private var filtroModalidad: ModalidadBrida?
    /// Barra de filtros plegada, recordada entre sesiones.
    @AppStorage("b4.motores.filtros.plegada") private var barraPlegada = false
    @AppStorage("b4.motores.pruebasPesadas.filtros.plegada") private var barraPruebasPlegada = false

    private var filas: [FilaMotor] {
        MotorDatos.filas(
            almacen.motoresCatalogo.valor,
            curvas: almacen.curvasMotores,
            benchmarkMultimedia: almacen.benchmarkMultimediaMotores
        )
    }

    private static func claves(_ fila: FilaMotor) -> [String?] {
        fila.modalidades.map(\.rawValue) + fila.modalidadesFueraTaxonomia
    }

    private func filtradas(_ filas: [FilaMotor]) -> [FilaMotor] {
        filas.filter {
            (consultaFicha == nil || $0.id == consultaFicha)
                && ModalidadBrida.coincide(claves: Self.claves($0), con: filtroModalidad)
        }
    }

    /// Nombre visible de cada modelo (el mismo que ve el Inventario).
    private var nombres: [String: String] {
        almacen.nombresModelos
    }
    private var avisos: [AvisoCache] {
        MotorDatos.regresiones(almacen.usoMotores.valor, instalados: almacen.idsInstalados, nombres: nombres)
    }

    /// Catálogo y servicios fallan a la vez: se muestra un único bloque de error, no dos casi iguales.
    private var fallaTodo: Bool {
        if case .error = almacen.motoresCatalogo.fase, case .error = servicios.fase { return true }
        return false
    }

    /// Hay una lectura del catálogo que mostrar (aunque sea vacía): el filtro y
    /// el recuento no se pintan sobre el estado de carga o de error.
    private var hayCatalogo: Bool {
        switch almacen.motoresCatalogo.fase {
        case .listo, .obsoleto, .vacio: return true
        case .cargando, .error: return false
        }
    }

    private var decisionesVeto: AccionesVetoMotor {
        AccionesVetoMotor(
            deshaciendo: instalacion.deshaciendo,
            error: instalacion.errorDecision,
            proponer: { motor, version in
                mostrandoInstalacion = true
                Task { await instalacion.preparar(motor, version: version) }
            },
            deshacer: { decision in
                Task { if await instalacion.deshacer(decision) { await almacen.cargarMotores() } }
            }
        )
    }

    var body: some View {
        contenidoPrincipal
    }

    /// Contenido de la sección; el indicador «Actualizando…» se superpone sin mover el layout.
    private var contenidoPrincipal: some View {
        // Una vez por dibujo: cada fila sale de cruzar el catálogo con todas las medidas.
        let filas = modo == .lista ? self.filas : []
        let filtradas = self.filtradas(filas)
        return ContenedorSeccion {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if let motivo = almacen.motoresCatalogo.errorInstantanea {
                    AvisoInstantanea(motivo: motivo, hora: almacen.motoresCatalogo.horaInstantanea) {
                        Task { await almacen.cargarMotores() }
                    }
                }
                // Qué se mira y con qué filtro, en la misma fila.
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    MenuBrida(TextosZona02d.t("motores.vista-menu"),
                              opciones: ModoVistaMotores.allCases.map { ($0, $0.titulo) },
                              seleccion: $modo, mostrarEtiqueta: false)
                        .fixedSize()
                    // Mientras el catálogo se lee, «0 motores» sería un dato falso:
                    // el filtro y su recuento aparecen con la primera lectura.
                    if modo == .lista, hayCatalogo {
                        BarraModalidadSeccion(
                            seccion: TextosZona02d.t("comun.motores"), recuentos: ModalidadBrida.recuentos(filas.map(Self.claves)),
                            filtradas: ListaMotores.motoresDeBrida(filtradas), total: ListaMotores.motoresDeBrida(filas),
                            singular: TextosZona02d.t("motores.recuento-uno"), plural: TextosZona02d.t("motores.recuento-otros"),
                            seleccion: $filtroModalidad, plegada: $barraPlegada)
                    }
                }
                if modo == .pruebasPesadas, pruebasPesadas.fase == .listo {
                    BarraFiltrosPruebasPesadas(almacen: pruebasPesadas, plegada: $barraPruebasPlegada)
                }
            }
        } contenido: {
            PorPiezas(espacio: Estilo.espacioTarjeta) {
                if modo == .lista, !avisos.isEmpty { AvisoCacheCompacto(avisos: avisos) }
                // Sin piezas que falten, el panel no ocupa nada: tampoco deja su separación.
                VStack(alignment: .leading, spacing: 0) {
                    if modo == .lista { PanelPiezasFaltantes() }
                    PorPiezas(espacio: Estilo.espacioTarjeta) {
                        if modo == .lista, !fallaTodo { PanelMotoresServicio() }
                        contenido(filas: filas, filtradas: filtradas)
                    }
                }
            }
        }
        .cabeceraBrida(
            subtitulo: TextosZona02d.t("motores.subtitulo"),
            // La edad completa vive en el indicador de la cabecera y en el
            // botón «Actualizar»; no se repite una frase en cada pantalla.
            lectura: nil,
            indicador: IndicadorCabecera.desde(almacen.motoresCatalogo)
        )
        .environment(instalacion)
        .environment(servicios)
        .task {
            // Solo capturas: deja elegido un filtro de modalidad para poder
            // fotografiar el vacío del filtro sin pulsar nada.
            if let modalidad = ArgumentosCaptura.filtroModalidad() { filtroModalidad = modalidad }
            if ArgumentosCaptura.motores() == "curvas" { modo = .curvas }
            if ArgumentosCaptura.motores() == "servidores" { modo = .servidores }
            if ArgumentosCaptura.motores() == "novedades" { modo = .novedades }
            if ArgumentosCaptura.motores() == "pruebas" || ArgumentosCaptura.motores() == "pruebas_pesadas" {
                modo = .pruebasPesadas
            }
            if ArgumentosCaptura.benchmark() != nil || ArgumentosCaptura.modalidadBenchmark() != nil {
                modo = .benchmarks
            }
            if let modalidad = ArgumentosCaptura.modalidadBenchmark().flatMap(PestanaBenchmark.init(rawValue:)) {
                modalidadBenchmark = modalidad
            }
            if ArgumentosCaptura.novedades() != nil { modo = .novedades }
            if ArgumentosCaptura.autopiloto() == "vigilancia" { modo = .novedades }
            if modo == .pruebasPesadas { await pruebasPesadas.cargar() }
            // Las actualizaciones son complementarias y no deben serializarse
            // delante del catálogo que da contenido útil a esta pantalla.
            Task { await LecturaAlEntrar.leer(actualizaciones) { await actualizaciones.cargar(.motor) } }
            await LecturaAlEntrar.motores(almacen)
            if let inventario = Seccion.todasPorId["inventario"] { await almacen.cargarSiHaceFalta(inventario) }
        }
        .onChange(of: modo, initial: true) { _, nuevo in
            // Estado compartido para que «Deshacer» de «Enviar a… › Benchmark»
            // devuelva la pestaña exacta, no una aproximación.
            let compartido = EstadoMotoresCompartido.compartido
            compartido.pestana = nuevo == .benchmarks
                ? "benchmark_\(modalidadBenchmark.rawValue)"
                : nuevo.rawValue
            if nuevo == .pruebasPesadas, pruebasPesadas.casos.isEmpty {
                Task { await pruebasPesadas.cargar() }
            }
        }
        .onChange(of: modalidadBenchmark) { _, modalidad in
            guard modo == .benchmarks else { return }
            EstadoMotoresCompartido.compartido.pestana = "benchmark_\(modalidad.rawValue)"
        }
        .onChange(of: consultaFicha, initial: true) { _, consulta in
            EstadoMotoresCompartido.compartido.consulta = consulta
        }
        .alActualizarBrida("motores") {
            if modo == .pruebasPesadas {
                Task { await pruebasPesadas.cargar() }
            }
        }
        .anotaPestana(modo == .benchmarks ? "benchmark_\(modalidadBenchmark.rawValue)" : modo.rawValue,
                      de: "motores", en: secciones)
        .onChange(of: secciones.solicitudControlUI, initial: true) { _, pedido in
            guard let pedido, pedido.seccion == "motores" else { return }
            consultaFicha = pedido.consulta
            defer { secciones.consumirControl(pedido.id) }
            guard let valor = pedido.pestana,
                  let seleccion = SeleccionPestanaMotores(rawValue: valor) else { return }
            switch seleccion {
            case .vista(let vista):
                modo = vista
            case .benchmark(let modalidad):
                modo = .benchmarks
                modalidadBenchmark = modalidad
            }
        }
        .onDisappear { instalacion.detenerObservador() }
        .hojaBrida(isPresented: $mostrandoInstalacion) {
            InstalacionMotorVista(instalacion: instalacion, avisos: avisos)
        }
        .hojaBrida(isPresented: $descubrirAbierto) {
            DescubrimientoVista(categoria: .motor)
        }
    }

    /// Abre el Asistente con un plan efímero `autopiloto`: nunca descarga ni
    /// instala.
    private func planificarAutopiloto(_ objetivo: ObjetivoAutopiloto) {
        almacen.asistente.objetivoAutopiloto = objetivo
        almacen.asistente.entrada = objetivo.id
        almacen.asistente.planAutopiloto = nil
        almacen.asistente.confirmacionPlan = false
        secciones.abrirAsistente(.ficha)
        Task { await almacen.prepararPlanAutopiloto(objetivo) }
    }

    @ViewBuilder
    private func contenido(filas: [FilaMotor], filtradas: [FilaMotor]) -> some View {
        if modo == .benchmarks {
            // `benchmark-multimedia` dispone de su propio historial; la lectura
            // de `motores` de Motores no debe dejar vacía esta pestaña mientras
            // termina el catálogo general.
            VistaBenchmarks(pestana: $modalidadBenchmark, modeloInicial: consultaFicha)
        } else if modo == .pruebasPesadas {
            VistaPruebasPesadas(almacen: pruebasPesadas, nombres: nombres)
        } else if modo == .runtimes {
            // Los runtimes no dependen del catálogo de `motores`; se leen
            // aparte.
            VistaElementosActualizables(categoria: .runtime, consultaFicha: consultaFicha)
        } else if modo == .nodos {
            VistaElementosActualizables(categoria: .nodo, consultaFicha: consultaFicha)
        } else {
            switch almacen.motoresCatalogo.fase {
            case .cargando:
                // El esqueleto recibe las columnas de la propia tabla: la carga
                // conserva los anchos, la alineación y el alto de fila reales.
                EstadoCargando(seccion: TextosZona02d.t("esqueleto.el-catalogo-de-motores"),
                               forma: .tablaColumnas,
                               columnas: ListaMotores.columnasEsqueletoCarga)
            case let .error(mensaje):
                if fallaTodo {
                    // El catálogo y los servicios vienen de la misma lectura: si la causa es una, se dice una vez.
                    let otra = servicios.errorTexto ?? TextosZona02e.t("app.vista-motores.sin-causa")
                    EstadoSinDatos(titulo: TextosZona02d.t("motores.error-todos"),
                                   causa: mensaje == otra ? mensaje : TextosZona02d.t("motores.error-detalle", "\(mensaje)", "\(otra)"),
                                   esError: true) {
                        Task { await almacen.cargarMotores() }
                        Task { await servicios.cargar(con: almacen) }
                    }
                } else {
                    EstadoSinDatos(titulo: TextosZona02d.t("explorador.no-se-pudo-leer-catalogo"), causa: mensaje,
                                   esError: true) { Task { await almacen.cargarMotores() } }
                }
            case .vacio:
                let contrato = ContratoVacioBrida(
                    titulo: TextosZona02d.t("motores.vacio-titulo"),
                    ayuda: TextosZona02d.t("motores.vacio-ayuda"),
                    icono: IconoBrida.seccion("motores"),
                    accion: AccionEstadoBrida(TextosZona02d.t("ux.volver-a-leer")) {
                        Task { await almacen.cargarMotores() }
                    })
                EstadoSinDatos(vacio: contrato)
            case .listo, .obsoleto:
                if almacen.motoresCatalogo.fase == .obsoleto, let marca = almacen.motoresCatalogo.marca {
                    AvisoObsoletoBarra(marca: marca)
                }
                switch modo {
                case .servidores:
                    PorPiezas(espacio: Estilo.espacioTarjeta) {
                        PanelApiUnificada()
                        PanelControlServidoresMotor()
                        PanelServidores()
                    }
                case .runtimes, .nodos:
                    // Ya se atienden arriba, antes de leer el catálogo de `motores`: no
                    // dependen de él.
                    EmptyView()
                case .lista:
                    ListaMotores(filas: filtradas,
                                 resumenCatalogo: ListaMotores.resumenInstalados(
                                     instalados: ListaMotores.instalados(filas), total: ListaMotores.motoresDeBrida(filas)),
                                 nombres: nombres,
                                 actualizaciones: actualizaciones,
                                 inventario: almacen.inventario.valor ?? [],
                                 preparar: { fila in
                                     mostrandoInstalacion = true
                                     Task { await instalacion.preparar(fila.id) }
                                 },
                                 decisiones: decisionesVeto,
                                 planificar: planificarAutopiloto,
                                 descubrir: { descubrirAbierto = true })
                        .equatable()
                case .curvas:
                    CurvasMotorVista(curvas: almacen.curvasMotores,
                                     motores: almacen.motoresCatalogo.valor?.motores ?? [],
                                     nombres: nombres,
                                     seleccionForzada: ArgumentosCaptura.curvas(),
                                     abrirBenchmarks: { modo = .benchmarks })
                case .benchmarks:
                    VistaBenchmarks(pestana: $modalidadBenchmark, modeloInicial: consultaFicha)
                case .pruebasPesadas:
                    VistaPruebasPesadas(almacen: pruebasPesadas, nombres: nombres)
                case .novedades:
                    VistaNovedadesMotores(
                        motoresCatalogo: almacen.motoresCatalogo.valor?.motores ?? [],
                        abrirPropuesta: { id in
                            mostrandoInstalacion = true
                            Task { await instalacion.preparar(id) }
                        },
                        planificar: planificarAutopiloto
                    )
                }
                if let job = instalacion.job {
                    ProgresoInstalacionVista(job: job)
                }
            }
        }
    }
}

/// Aviso de regresión de caché en una línea. Las cifras quedan a la vista y el
/// texto completo vive en el tooltip y en «Detalle»; el primer pliegue no repite
/// modelo, motor y versión.
private struct AvisoCacheCompacto: View {
    let avisos: [AvisoCache]
    @State private var abierto = false

    private var resumenCifras: String { avisos.first?.titular ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            // Toda la banda abre el detalle: sin un botón «Detalle» que repita
            // la acción que ya sugiere el chevron.
            Button { abierto.toggle() } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .accessibilityHidden(true)
                    Text(resumenCifras)
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                        .lineLimit(1)
                        .tooltipBrida(avisos.first?.resumen ?? resumenCifras)
                    Spacer(minLength: 0)
                    IconoPixel(abierto ? .desplegableAbierto : .desplegableCerrado)
                        .foregroundStyle(Estilo.textoSecundario)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            .accessibilityLabel(abierto ? TextosZona02d.t("motores.ocultar-detalle-accesible") : TextosZona02d.t("motores.ver-detalle-accesible"))
            if abierto {
                ReglaBrida()
                ForEach(avisos) { aviso in
                    Text(aviso.resumen)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .margenCaja(Estilo.espacioTarjeta)
        .cajaBrida()
        .accessibilityElement(children: .contain)
    }
}
