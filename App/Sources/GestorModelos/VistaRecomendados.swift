//
//  VistaRecomendados.swift — qué cabe en este Mac, caché + refresco `trabajo`
//
//  Arriba, el que Brida elegiría y por qué. Debajo, los demás en una lista densa: qué hace cada uno, cuánto
//  ocupa, que cabe, lo deprisa que contesta y «Descargar». Motor, formato y cifras van en «Datos».
//  Solo lee la caché local, que el servicio renueva cada 12 horas; «Actualizar» la pide ya.
//  Los descartes se muestran tal cual, con su motivo. Ningún dato se recalcula aquí.
//

import GestorModelosCore
import SwiftUI

private struct DescarteFila: Identifiable {
    let id: String
    let texto: String
}

struct VistaRecomendados: View {
    // La vista real lee las señales de las cachés locales del backend; las
    // pruebas inyectan su propio lector y nunca lanzan el ejecutable.
    @State private var almacen: AlmacenRecomendados
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @Environment(EstadoSecciones.self) private var secciones
    @State private var ancho: CGFloat = 900
    /// La modalidad la declaran las señales del caché; nunca se deduce.
    @State private var filtroModalidad: ModalidadBrida?
    /// Búsqueda por repositorio, en la misma barra que el Inventario.
    @State private var consulta = ""
    @AppStorage("recomendados.barraFiltrosPlegada") private var barraPlegada = false
    /// Forma y densidad propias de Recomendados.
    @State private var modo: ModoVistaBrida
    @State private var densidad: DensidadVistaBrida
    private let defaults: UserDefaults
    /// Ancla del elemento que encabeza el scroll al conmutar.
    @State private var arriba: String?
    @State private var ancla: AnclaDesplazamiento?
    /// Propuesta de instalación del motor cuando el plan no tiene uno instalado. El
    /// primer pliegue muestra los cuatro primeros; el resto queda en «Ver más».
    @State private var mostrarTodosCandidatos = false
    private static let limiteCandidatos = 4
    /// Ver los ocultos con su motivo para poder devolverlos; y el formulario
    /// inline de «No me interesa» del candidato pendiente.
    @State private var mostrarOcultos = false
    @State private var ocultarCandidato: CandidatoRecomendacion? = nil

    private var verRendimiento: Bool { Estilo.anchoEnPlano(ancho) >= 640 }

    init(lector: (any LectorRecomendaciones)? = nil,
         senales: (any LectorSenalesRecomendaciones)? = LectorSenalesBackend(),
         defaults: UserDefaults = .standard,
         almacen compartido: AlmacenRecomendados? = nil) {
        self.defaults = defaults
        _modo = State(initialValue: PreferenciaVista.modo(de: "recomendados", defaults: defaults))
        _densidad = State(initialValue: PreferenciaVista.densidad(de: "recomendados", defaults: defaults))
        _almacen = State(initialValue: compartido ?? AlmacenRecomendados(
            lector: lector ?? Self.lectorRecomendaciones(), lectorSenales: senales
        ))
    }

    /// Una captura sembrada con `--almacen` nunca lee el caché personal del usuario.
    private static func lectorRecomendaciones() -> any LectorRecomendaciones {
        guard ArgumentosCaptura.hayDatosDemostracion(),
              let ruta = AlmacenBrida.valor(),
              let almacen = AlmacenBrida.rutaValida(ruta) else {
            return LectorRecomendacionesSistema()
        }
        let directorio = almacen.appendingPathComponent(".local/state/modelos-motores", isDirectory: true)
        return LectorRecomendacionesEnAlmacen(directorio: directorio)
    }

    var body: some View {
        contenido
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .cabeceraBrida(
                subtitulo: TextosZona02d.t("recomendados.subtitulo"),
                marca: almacen.cache.fase == .obsoleto ? nil : almacen.cache.marca
            )
            .task {
                await LecturaAlEntrar.recomendados(almacen)
                await almacen.seguirCache()
            }
            .presencia(en: almacen.presencia, alAparecer: { almacen.alAparecer() }, alIrse: { almacen.detenerObservador() })
            .onChange(of: modo) { _, nuevo in
                let destino = AnclaVista.ancla(seleccion: nil, arriba: arriba, visibles: candidatos.map(\.id))
                arriba = destino
                if let destino { ancla = AnclaDesplazamiento(id: destino, destino: nuevo) }
                PreferenciaVista.guardar(modo: modo, densidad: densidad, en: "recomendados", defaults: defaults)
            }
            .onChange(of: densidad) { _, _ in
                PreferenciaVista.guardar(modo: modo, densidad: densidad, en: "recomendados", defaults: defaults)
            }
            .onChange(of: secciones.solicitudControlUI, initial: true) { _, pedido in
                guard let pedido, pedido.seccion == "recomendados" else { return }
                if let consulta = pedido.consulta { self.consulta = consulta }
                if let modalidad = pedido.pestana.flatMap(ModalidadBrida.init(rawValue:)) { filtroModalidad = modalidad }
                secciones.consumirControl(pedido.id)
            }
            .alActualizarBrida("recomendados") { pedirRefresco() }
    }

    /// Pide ya una lista nueva, salvo que una condición global lo bloquee (⌘R, el aviso y los botones comparten esta
    /// puerta). No pregunta: solo lee fichas públicas, que es lo mismo que el servicio hace solo.
    private func pedirRefresco() {
        guard app?.motivoBloqueo(para: .refrescarRecomendaciones) == nil else { return }
        Task { await almacen.iniciarRefresco() }
    }

    // MARK: - Contenido

    @ViewBuilder
    private var contenido: some View {
        // `--estado=…` (solo capturas) fuerza la fase; sin el argumento es la real.
        switch ArgumentosEstados.fase(almacen.cache.fase, seccion: "recomendados") {
        case .cargando:
            ContenedorSeccion(ancla: ancla) { barraFiltros } contenido: {
                EstadoCargando(seccion: TextosZona02d.t("esqueleto.las-recomendaciones"),
                               forma: .deSeccion("recomendados", modoRecomendados: modo),
                               columnas: { _ in ColumnasEsqueleto.desde(columnasCandidatos) })
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
            }
        case .error(let motivo):
            ContenedorSeccion(ancla: ancla) {
                barraFiltros
            } contenido: {
                VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                    EstadoSinDatos(titulo: TextosZona02d.t("recomendados.cache-sin-leer"), causa: motivo, esError: true) {
                        Task { await almacen.cargarCache() }
                    }
                    moduloDescubrimiento
                }
                .padding(.horizontal, Estilo.espacioMargen)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
            }
        case .vacio:
            ContenedorSeccion(ancla: ancla) {
                barraFiltros
            } contenido: {
                VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                    let contrato = ContratoVacioBrida(
                        titulo: TextosZona02d.t("recomendados.sin-recomendaciones"),
                        ayuda: TextosZona02d.t("recomendados.sin-recomendaciones-ayuda"),
                        icono: IconoBrida.seccion("recomendados"),
                        accion: AccionEstadoBrida(TextosZona02d.t("recomendados.refrescar-titulo")) {
                            pedirRefresco()
                        })
                    EstadoSinDatos(vacio: contrato, bloqueo: .refrescarRecomendaciones).centrado()
                    moduloDescubrimiento
                }
                .padding(.horizontal, Estilo.espacioMargen)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
            }
        case .listo, .obsoleto:
            lista
        }
    }

    private var lista: some View {
        ContenedorSeccion(ancla: ancla) {
            barraFiltros
        } contenido: {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                if almacen.cache.fase == .obsoleto, let marca = almacen.cache.marca {
                    // Una sola acción de actualizar: la de la barra superior.
                    HStack(spacing: Estilo.espacioMicro) {
                        IconoPixel(.desactualizado)
                            .foregroundStyle(Estilo.estadoTrabajando)
                            .accessibilityHidden(true)
                        Text(marca.capturado.map { TextosZona02d.t("recomendados.lista-de", MarcaFrescura.antiguedad($0)) }
                            ?? TextosZona02d.t("comun.sin-fecha"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .lineLimit(1).tooltipBrida(marca.frasePendiente())
                    }
                    .accessibilityElement(children: .combine)
                }
                trabajoRefresco
                if let destacado, let cache = almacen.cache.valor {
                    RecomendadoParaEsteMac(candidato: destacado, contexto: almacen.contexto, evaluados: cache.evaluados,
                                           otras: almacen.otrasVersiones(de: destacado),
                                           descargarOtra: { version in Task { await almacen.abrirPlan(version) } }) {
                        Task { await almacen.abrirPlan(destacado) }
                    }
                }
                // Los candidatos son la tarea de esta pantalla; lo demás queda debajo.
                candidatosLista
                moduloPerfiles
                if let rec = almacen.cache.valor?.recomendacionEmbeddings {
                    ModuloRecomendacionEmbeddings(rec: rec)
                }
                moduloDescubrimiento
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        }
    }

    // MARK: - Helpers de la recomendación de embeddings por modalidad

    /// Título de la modalidad de embeddings según el idioma activo.
    static func tituloModalidadEmbeddings(
        _ clave: String,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        let respaldos = ["texto_codigo": TextosZona02e.t("app.vista-recomendados.texto-codigo"), "imagen": TextosZona02e.t("core.presentacion-artefacto.imagen"), "audio": "Audio", "video": TextosZona02e.t("core.presentacion-artefacto.video")]
        return FormatoNumeros.textoCatalogo(
            "recomendados.embeddings.modalidad.\(clave)",
            respaldo: respaldos[clave] ?? clave,
            locale: locale
        )
    }

    /// Estado de la recomendación de una modalidad: si la medición cambia el modelo o se mantiene.
    static func estadoEmbeddings(
        _ cambio: Bool?,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        if cambio == true {
            return FormatoNumeros.textoCatalogo(
                "recomendados.embeddings.estado.cambio",
                respaldo: "Mejor que el que usas",
                locale: locale
            )
        }
        return FormatoNumeros.textoCatalogo(
            "recomendados.embeddings.estado.mantiene",
            respaldo: "Es el que ya usas",
            locale: locale
        )
    }

    /// Cuántas búsquedas acierta el modelo de la modalidad, o nil si no hay medida (entonces no se inventa).
    static func metricasEmbeddings(_ metricas: MetricasEmbeddings?) -> String? {
        guard let metricas, let recall = metricas.recall10 else { return nil }
        return TextosZona02d.t("recomendados.metricas-embeddings", FormatoNumeros.entero(Int((recall * 100).rounded())))
    }

    private var moduloDescubrimiento: some View {
        // El catálogo y las novedades son secundarios: no ocupan el primer pliegue.
        DesplegableBrida(TextosZona02d.t("motores.inventario.descubrir"), tituloAbierto: TextosZona02d.t("recomendados.ocultar-descubrimiento")) {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                VistaDescubrimientoRecomendados(
                    fichas: almacen.catalogoMotores,
                    radar: almacen.radarLoras,
                    versionCatalogo: almacen.catalogoVersion,
                    errorCatalogo: almacen.errorSenales,
                    reintentar: { Task { await almacen.cargarCache() } },
                    refrescar: { pedirRefresco() }
                ) { entrada, titulo, modalidad in
                    Task { await almacen.abrirPlan(entrada, titulo: titulo, modalidadClave: modalidad) }
                }
                VistaNovedadesX(
                    prepararPlan: { entrada, titulo, modalidad in
                        Task { await almacen.abrirPlan(entrada, titulo: titulo, modalidadClave: modalidad) }
                    },
                    actualizarCatalogo: { version, fichas in
                        almacen.fusionarCatalogo(version: version, fichas: fichas)
                    }
                )
                descartes
                notas
            }
        }
        .tooltipBrida(TextosZona02d.t("recomendados.descubrimiento-ayuda"))
    }

    /// La misma barra de una línea que el Inventario (búsqueda, «Filtros (n)», chips,
    /// vista y densidad), con el orden propio de Recomendados.
    private var barraFiltros: some View {
        BarraFiltrosBrida(
            consulta: $consulta, indicacion: TextosZona02d.t("filtros.filtrar"), seccion: TextosZona02d.t("recomendados.seccion"),
            activos: filtrosActivos, vista: $modo, densidad: $densidad,
            recuento: !ArgumentosEstados.fase(almacen.cache.fase, seccion: "recomendados").sePuedeContar ? "" : TextosZona02d.cantidad(candidatos.count + (destacado == nil ? 0 : 1), uno: "inventario.modelo-uno", varios: "inventario.modelo-otros"),
            plegada: $barraPlegada
        ) {
            MenuBrida(TextosZona02d.t("inventario.orden"),
                      opciones: OrdenRecomendados.allCases.map { ($0, $0.titulo) },
                      seleccion: $almacen.orden)
                .tooltipBrida(TextosZona02d.t("recomendados.ordenar-lista"))
                .accessibilityLabel(TextosZona02d.t("recomendados.orden-lista", "\(almacen.orden.titulo)"))
        } filtros: {
            filtrosModalidad
        }
    }

    private var filtrosActivos: [FiltroActivoBrida] {
        guard let filtroModalidad else { return [] }
        return [FiltroActivoBrida(id: "modalidad", titulo: filtroModalidad.titulo) {
            self.filtroModalidad = nil
        }]
    }

    /// Opciones del menú «Filtros»: «Todas» y cada modalidad con candidatos.
    private var filtrosModalidad: some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(TextosZona02d.t("modalidad.modalidad"))
                .padding(.bottom, Estilo.espacioMicro)
            FiltroOpcionBrida(titulo: TextosZona02d.t("x.filtro.todas"), recuento: todosLosCandidatos.count,
                              elegida: filtroModalidad == nil) { filtroModalidad = nil }
            ForEach(ModalidadBrida.allCases) { modalidad in
                let recuento = recuentosModalidad[modalidad] ?? 0
                if recuento > 0 || filtroModalidad == modalidad {
                    FiltroOpcionBrida(titulo: modalidad.titulo, recuento: recuento,
                                      elegida: filtroModalidad == modalidad) { filtroModalidad = modalidad }
                }
            }
        }
    }

    // MARK: - Candidatos

    private var todosLosCandidatos: [CandidatoRecomendacion] {
        almacen.candidatosOrdenados
    }

    /// Quien busca o filtra ya sabe lo que quiere: entonces el recomendado es uno más de la lista.
    private var destacado: CandidatoRecomendacion? {
        filtroModalidad == nil && textoBuscado.isEmpty ? almacen.recomendado : nil
    }

    private var textoBuscado: String { consulta.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var candidatos: [CandidatoRecomendacion] {
        let texto = textoBuscado
        let destacado = destacado?.id
        return todosLosCandidatos.filter {
            $0.id != destacado && ModalidadBrida.coincide(claves: ModalidadesDeclaradas.claves(candidato: $0),
                                    con: filtroModalidad)
                && (texto.isEmpty || $0.repo.lowercased().contains(texto))
        }
    }

    private var recuentosModalidad: [ModalidadBrida: Int] {
        ModalidadBrida.recuentos(todosLosCandidatos.map(ModalidadesDeclaradas.claves(candidato:)))
    }

    private var candidatosLista: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if candidatos.isEmpty, destacado != nil {
                EmptyView()
            } else if candidatos.isEmpty {
                Text(almacen.ocultosRegistrados.isEmpty
                     ? TextosZona02d.t("recomendados.sin-candidatos-caben")
                     : TextosZona02d.t("recomendados.todos-ocultos"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            } else {
                if destacado != nil { EtiquetaBrida(TextosZona02d.t("recomendado.otros")) }
                switch modo {
                case .lista:
                    let columnas = columnasCandidatos
                    TablaBrida(tabla: "recomendados", columnas: columnas, datos: visibles) { candidato in
                        fila(candidato, columnas: columnas).id(candidato.id)
                    }
                    .accessibilityLabel(TextosZona02d.t("recomendados.candidatos-accesible"))
                    .accessibilityRotor(TextosZona02d.t("recomendados.seccion")) {
                        ForEach(candidatos) { candidato in
                            AccessibilityRotorEntry(candidato.repo, id: candidato.id)
                        }
                    }
                case .rejilla:
                    rejillaCandidatos
                }
                if candidatos.count > Self.limiteCandidatos {
                    Button {
                        mostrarTodosCandidatos.toggle()
                    } label: {
                        HStack(spacing: Estilo.espacioMicro) {
                            IconoPixel(mostrarTodosCandidatos ? .plegarNavegacion : .masResultados)
                            Text(mostrarTodosCandidatos ? TextosZona02d.t("recomendados.ver-menos") : TextosZona02d.t("recomendados.ver-resto", FormatoNumeros.entero(candidatos.count - Self.limiteCandidatos)))
                        }
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(mostrarTodosCandidatos
                        ? TextosZona02d.t("recomendados.muestra-cuatro")
                        : TextosZona02d.t("recomendados.muestra-todos"))
                    .accessibilityLabel(mostrarTodosCandidatos ? TextosZona02d.t("recomendados.ver-menos-candidatos") : TextosZona02d.t("recomendados.ver-mas-candidatos"))
                }
            }
            pieFormularioOcultar
            pieOcultos
            notasDeContexto
        }
    }

    /// Lo que la lista no sabe, dicho una sola vez: si no se pudo leer lo instalado y
    /// los fallos de guardado.
    @ViewBuilder
    private var notasDeContexto: some View {
        let notas = Self.notasDeContexto(
            estado: almacen.estadoInstalados,
            avisoPersistencia: almacen.avisoPersistencia,
            avisoOcultos: almacen.avisoOcultos)
        if !notas.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ForEach(notas, id: \.self) { nota in
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                        IconoPixel(.informacion)
                            .foregroundStyle(Estilo.textoSecundario)
                            .accessibilityHidden(true)
                        Text(nota)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    static func notasDeContexto(
        estado: EstadoInstaladosRecomendados, avisoPersistencia: String?, avisoOcultos: String?
    ) -> [String] {
        var notas: [String] = []
        switch estado {
        case .noDisponible:
            notas.append(TextosZona02d.t("recomendados.no-leido-instalados"))
        case .listo, .sinLeer, .leyendo:
            break
        }
        if let avisoPersistencia { notas.append(avisoPersistencia) }
        if let avisoOcultos { notas.append(avisoOcultos) }
        return notas
    }

    // MARK: - Recomendación por perfil (comparación ciega)

    /// Título del perfil de uso: clave localizada con respaldo en español.
    static func tituloPerfil(_ clave: String) -> String {
        TextosBrida.texto("recomendados.perfil.\(clave)",
                          respaldo: clave == "vision" ? TextosZona02e.t("barra.modelo.vision") : (clave == "codigo" ? TextosZona02e.t("app.vista-recomendados.codigo") : TextosZona02e.t("core.adjuntos-asistente.texto")))
    }

    /// Estado de la selección del perfil: clave localizada con respaldo en español.
    static func estadoPerfil(_ estado: String) -> String {
        switch estado {
        case "recomendado":
            return TextosBrida.texto("recomendados.perfil.estado.recomendado", respaldo: "Recomendado")
        case "sin-línea-base":
            return TextosBrida.texto("recomendados.perfil.estado.sin_linea_base", respaldo: "Es el que usa Brida; aún no se ha comparado con otros.")
        default:
            return TextosBrida.texto("recomendados.perfil.estado.sin_dato", respaldo: "Aún no hay ninguno medido en este Mac.")
        }
    }

    /// La fuente de idioma de las descripciones de perfil: la misma que la de los
    /// títulos localizados (TextosBrida, el bundle de Core). Explícita y siempre
    /// pasada por la vista; sin valor por omisión que se pueda desviar del catálogo.
    static var idiomaDeLasDescripciones: String { TextosBrida.idiomaVigente }

    /// Descripción del perfil en el idioma pedido. `idiomaPreferido` es obligatorio:
    /// la vista siempre pasa la fuente de los títulos (`idiomaDeLasDescripciones`).
    static func descripcionEnIdioma(_ descripcion: [String: String], idiomaPreferido: String) -> String? {
        let base = idiomaPreferido.lowercased()
            .split(separator: "-").first.map(String.init) ?? "es"
        let orden: [String]
        switch base {
        case "en": orden = ["en", "es", "zh"]
        case "zh": orden = ["zh", "es", "en"]
        default: orden = ["es", "en", "zh"]
        }
        for idioma in orden {
            if let texto = descripcion[idioma]?.trimmingCharacters(in: .whitespacesAndNewlines), !texto.isEmpty {
                return texto
            }
        }
        return nil
    }

    /// Recomendación por perfil de uso (comparación ciega). Solo lectura de la caché:
    /// si la parte ciega falló o no hay caché, se muestra lo que hay, sin inventar datos.
    /// Si la parte ciega falló y no hay perfiles, se muestra el motivo en vez de hacer
    /// desaparecer el módulo.
    @ViewBuilder
    private var moduloPerfiles: some View {
        if let ciega = almacen.cache.valor?.recomendacionPorPerfil {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                ReglaBrida()
                Text(TextosBrida.texto("recomendados.perfil.titulo", respaldo: "El mejor para cada cosa"))
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                if let fila = Self.filaNoDisponible(ciega) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            Text(fila.titulo)
                                .font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto)
                            if let motivo = fila.motivo {
                                Text(motivo)
                                    .font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Estilo.espacioMicro)
                    .accessibilityElement(children: .combine)
                } else {
                    ForEach(RecomendacionPorPerfil.ordenPerfiles, id: \.self) { clave in
                        if let perfil = ciega.perfiles[clave] {
                            filaPerfil(clave: clave, perfil: perfil)
                        }
                    }
                }
            }
        }
    }

    /// La fila «No disponible» del módulo de perfiles: cuando la parte ciega no
    /// trae perfiles, el módulo muestra el estado de error en vez de desaparecer.
    /// Nil si hay perfiles (el módulo muestra sus filas).
    static func filaNoDisponible(_ ciega: RecomendacionPorPerfil) -> (titulo: String, motivo: String?)? {
        guard !ciega.perfiles.isEmpty else {
            return (TextosBrida.texto("recomendados.perfil.no_disponible", respaldo: "No disponible"),
                    motivoErrorPerfiles(ciega))
        }
        return nil
    }

    /// Causa legible del error que dejó la parte ciega, cuando hay estado de error
    /// (perfiles vacíos). Nil si hay perfiles o el error no trae motivo.
    static func motivoErrorPerfiles(_ ciega: RecomendacionPorPerfil) -> String? {
        guard ciega.perfiles.isEmpty else { return nil }
        guard let error = ciega.error else { return nil }
        return ErrorLegible.legible(error)
    }

    private func filaPerfil(clave: String, perfil: PerfilRecomendacion) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(Self.tituloPerfil(clave))
                    .font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto)
                if let descripcion = Self.descripcionEnIdioma(perfil.descripcion,
                                                              idiomaPreferido: Self.idiomaDeLasDescripciones) {
                    Text(descripcion)
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let aviso = Self.avisoLicenciaLegible(perfil.avisoLicencia) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                        IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                        Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            // Sin una comparación terminada, el que mejor ha ido en este Mac vale más que un «Sin dato».
            let rapido = perfil.estado == "recomendado" ? nil : almacen.masRapido(para: clave)
            VStack(alignment: .trailing, spacing: Estilo.espacioMicro) {
                if let nombre = rapido?.fila.modelo.nombreVisible ?? perfil.modelo.map({ perfil.nombre ?? NombreModelo.presentable($0) }) {
                    Text(nombre).font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto)
                }
                Text(rapido.map {
                    TextosBrida.texto("recomendados.perfil.estado.mas-rapido", respaldo: "El más rápido medido aquí: %@",
                                      causa: FormatoNumeros.tokS($0.tokS))
                } ?? Self.estadoPerfil(perfil.estado))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .padding(.vertical, Estilo.espacioMicro)
        .accessibilityElement(children: .combine)
    }

    /// La lista de ocultos con su motivo y el botón de devolver. Solo aparece
    /// cuando hay alguien ocultado; por defecto se pliega.
    private var pieOcultos: some View {
        let ocultos = almacen.ocultosRegistrados
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if !ocultos.isEmpty {
                ReglaBrida()
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.informacion)
                        .foregroundStyle(Estilo.textoSecundario)
                        .accessibilityHidden(true)
                    Text(TextosZona02d.cantidad(
                        ocultos.count,
                        uno: "recomendados.candidato-oculto-uno",
                        varios: "recomendados.candidatos-ocultos-otros"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    Spacer(minLength: 0)
                    Button(mostrarOcultos ? TextosZona02d.t("recomendados.ocultar-lista") : TextosZona02d.t("recomendados.ver-y-devolver")) {
                        mostrarOcultos.toggle()
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(mostrarOcultos ? TextosZona02d.t("recomendados.ocultar-lista-ocultos") : TextosZona02d.t("recomendados.ver-lista-ocultos"))
                }
                if mostrarOcultos {
                    ForEach(ocultos) { oculto in
                        HStack(alignment: .top, spacing: Estilo.espacioControl) {
                            IconoModelo(id: oculto.repo, tamano: 20, nombre: oculto.repo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(NombreModelo.etiqueta(oculto.repo).titulo)
                                    .font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto)
                                    .tooltipBrida(oculto.repo)
                                Text(TextosZona02d.t("recomendados.motivo", "\(oculto.motivo)"))
                                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Button(TextosZona02d.t("recomendados.devolver-a-recomendados")) {
                                almacen.desocultarModelo(repo: oculto.repo)
                            }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02d.t("recomendados.devolver-a", "\(NombreModelo.presentable(oculto.repo))"))
                        }
                    }
                }
            }
        }
    }

    /// Formulario inline «No me interesa» del candidato pendiente; vive bajo la
    /// lista para que exista una sola máquina de estado en la vista.
    @ViewBuilder
    private var pieFormularioOcultar: some View {
        if let ocultarCandidato {
            OcultosFormularioBrida(candidato: ocultarCandidato) { motivo in
                almacen.ocultarModelo(repo: ocultarCandidato.repo, motivo: motivo)
                self.ocultarCandidato = nil
            }
        }
    }

    private var visibles: [CandidatoRecomendacion] {
        mostrarTodosCandidatos ? candidatos : Array(candidatos.prefix(Self.limiteCandidatos))
    }

    /// Los demás candidatos como tarjetas de igual alto.
    private var rejillaCandidatos: some View {
        LazyVGrid(columns: columnasRejilla, alignment: .leading, spacing: Estilo.espacioTarjeta) {
            ForEach(visibles) { candidato in
                TarjetaCandidato(candidato: candidato,
                                 razon: almacen.razon(para: candidato),
                                 tokS: almacen.contexto.velocidad(de: candidato),
                                 densidad: densidad,
                                 otras: almacen.otrasVersiones(de: candidato),
                                 descargarOtra: { version in Task { await almacen.abrirPlan(version) } },
                                 onOcultar: { ocultarCandidato = candidato }) {
                    Task { await almacen.abrirPlan(candidato) }
                }
                .id(candidato.id)
                .menuContextualBrida([AccionMenuBrida(titulo: TextosZona02d.t("recomendados.preparar-plan")) {
                    Task { await almacen.abrirPlan(candidato) }
                }])
            }
        }
        .scrollTargetLayout()
        .zonaDeMenusBrida()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("recomendados.rejilla-accesible"))
    }

    private var columnasRejilla: [GridItem] {
        let minimo: CGFloat = densidad == .comoda ? 300 : 248
        let caben = RejillaFilasIguales.columnas(ancho: max(ancho, minimo),
                                                 minimo: minimo, espacio: Estilo.espacioTarjeta, maximo: 4)
        let total = RejillaFilasIguales.columnasSinSuelta(visibles.count, caben: caben)
        return Array(repeating: GridItem(.flexible(), spacing: Estilo.espacioTarjeta, alignment: .topLeading),
                     count: total)
    }

    /// Columnas de la lista de candidatos: el encabezado y cada fila leen esta especificación.
    private var columnasCandidatos: [ColumnaTabla<ColumnaCandidatos>] {
        var columnas: [ColumnaTabla<ColumnaCandidatos>] = [
            ColumnaTabla(.modelo, TextosZona02d.t("comun.modelo"), ancho: .flexible(minimo: 200)),
            ColumnaTabla(.encaje, TextosZona02d.t("x.ficha.tamano"), ancho: .fijo(EncajeVista.anchoColumna), alineacion: .fin),
        ]
        if verRendimiento {
            columnas.append(ColumnaTabla(.velocidad, TextosZona02d.t("recomendado.respuesta"), ancho: .fijo(116), alineacion: .fin))
        }
        columnas.append(ColumnaTabla(.accion, "", ancho: .fijo(112), alineacion: .fin))
        return columnas
    }

    private nonisolated enum ColumnaCandidatos: Hashable, Sendable { case modelo, encaje, velocidad, accion }

    private func fila(_ candidato: CandidatoRecomendacion, columnas: [ColumnaTabla<ColumnaCandidatos>]) -> some View {
        FilaTablaBrida(tabla: "recomendados", columnas: columnas) { columna in
            celdaCandidato(candidato, columna.clave).medirContenidoTabla()
        }
    }

    @ViewBuilder
    private func celdaCandidato(_ candidato: CandidatoRecomendacion, _ clave: ColumnaCandidatos) -> some View {
        switch clave {
        case .modelo:
            VStack(alignment: .leading, spacing: 3) {
                Text(NombreModelo.etiqueta(candidato.repo).titulo)
                    .font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto)
                    .tooltipBrida(candidato.repo)
                    .fixedSize(horizontal: false, vertical: true)
                Text(ParaQueSirve.frase(candidato))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                // Que cabe ya lo dice su columna: la razón se escribe si añade algo.
                let razon = almacen.razon(para: candidato)
                if razon.codigo != "cabe" {
                    Text(razon.texto)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let aviso = IdiomasModelo.aviso(candidato.idiomas) {
                    Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let aviso = Self.avisoLicenciaLegible(candidato.avisoLicencia) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                        IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                        Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // El formato, la memoria y el «por qué» son consulta, no lectura de cada fila.
                DesplegableBrida(TextosZona02d.t("recomendados.datos"), tituloAbierto: TextosZona02d.t("motores.ocultar")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detalle(candidato))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(TextosZona02d.t("recomendados.ocupa-memoria", "\(FormatoNumeros.gib(candidato.memoriaGib))", "\(FormatoNumeros.contexto(candidato.contexto))"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        porQue(candidato)
                        OtrasVersionesRecomendado(versiones: almacen.otrasVersiones(de: candidato)) { version in
                            Task { await almacen.abrirPlan(version) }
                        }
                        Button(TextosZona02d.t("recomendados.no-me-interesa")) {
                            ocultarCandidato = candidato
                        }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02d.t("recomendados.no-me-interesa-a", "\(NombreModelo.presentable(candidato.repo))"))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .encaje:
            EncajeVista(encaje: candidato.encaje)
        case .velocidad:
            let tokS = almacen.contexto.velocidad(de: candidato)
            Text(RitmoRespuesta(tokS: tokS).titulo)
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).lineLimit(1)
                .tooltipBrida(RazonYOrdenRecomendados.velocidad(tokS) ?? TextosZona02d.t("comun.sin-dato"))
        case .accion:
            Button(TextosZona02a.t("ejecucion.descargar")) {
                Task { await almacen.abrirPlan(candidato) }
            }
            .buttonStyle(.bridaSecundario)
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .deshabilitadaPorCondicion(
                .descargar,
                ayuda: TextosZona02d.t("recomendados.planificar-ayuda", "\(candidato.repo)"))
            .accessibilityLabel(TextosZona02d.t("recomendados.planificar-descarga", "\(NombreModelo.presentable(candidato.repo))"))
            .accessibilityIdentifier("b4.recomendados.planificar.\(candidato.repo)")
        }
    }

    /// El aviso de licencia llega del servicio en español; se enseña en el idioma de la persona.
    static func avisoLicenciaLegible(
        _ aviso: String?, frases: FrasesServicio = .compartidas, locale: Locale = IdiomaApp.localeActiva
    ) -> String? {
        guard let texto = aviso?.trimmingCharacters(in: .whitespacesAndNewlines), !texto.isEmpty else { return nil }
        return frases.t(texto, locale: locale)
    }

    /// Sustituye la jerga del caché por palabras de uso; no cambia ninguna cifra.
    static func motivoLegible(_ motivo: String) -> String {
        var limpio = FrasesServicio.compartidas.t(motivo)
        // «32768 tokens» → «32K tokens»: el contexto se escribe igual en toda la app.
        for coincidencia in limpio.matches(of: /(\d{4,}) tokens/).reversed() {
            if let n = Int(coincidencia.output.1) {
                limpio.replaceSubrange(coincidencia.range, with: TextosZona02d.t("recomendados.contexto-de", "\(FormatoNumeros.contexto(n))"))
            }
        }
        return limpio
            .replacingOccurrences(of: "wired base", with: TextosZona02d.t("recomendados.memoria-base"))
            .replacingOccurrences(of: "techo", with: TextosZona02d.t("recomendados.tope"))
            .replacingOccurrences(of: "(sin configuración: velocidad calculada suponiendo un modelo denso)",
                                  with: TextosZona02d.t("recomendados.velocidad-denso"))
            .replacingOccurrences(of: #"(?<=\d)[.,](?=\d)"#, with: IdiomaApp.localeActiva.decimalSeparator ?? ".",
                                  options: .regularExpression)
    }

    /// «Necesita 421,8 GB con 32K de contexto; el tope es 104 GB». Las cifras llegan en `falta`; una caché anterior no las
    /// trae y solo se dice que no cabe.
    static func descarteLegible(_ motivo: String, falta: MemoriaQueFalta?) -> String {
        if let falta {
            return TextosZona02d.t("recomendados.descarte-necesita", FormatoNumeros.gib(falta.necesitaGib),
                                   FormatoNumeros.contexto(falta.contexto), FormatoNumeros.gib(falta.topeGib))
        }
        return motivo.hasPrefix("no cabe ni con") ? TextosZona02d.t("ficha-catalogo.no-cabe") : motivoLegible(motivo)
    }

    private func detalle(_ candidato: CandidatoRecomendacion) -> String {
        Self.detalle(candidato, tokS: almacen.contexto.velocidad(de: candidato), verMotor: false, verRendimiento: false)
    }

    /// La velocidad solo se escribe cuando hay dato: la cabecera ya dice
    /// «Velocidad est.», así que un «Sin dato» suelto bajo la fila sobra.
    static func detalle(
        _ candidato: CandidatoRecomendacion, tokS: Double, verMotor: Bool, verRendimiento: Bool
    ) -> String {
        var partes = [candidato.formato.uppercased()]
        if let cuantizacion = candidato.cuantizacion { partes.append(cuantizacion) }
        if candidato.vision { partes.append(TextosZona02d.t("recomendados.vision")) }
        if !verMotor { partes.append(PresentacionEvento.motorPresentado(candidato.motor) ?? candidato.motor) }
        if !verRendimiento, let velocidad = RazonYOrdenRecomendados.velocidad(tokS) { partes.append(velocidad) }
        return partes.joined(separator: " · ")
    }

    // MARK: - Descartes y notas

    @ViewBuilder
    private var descartes: some View {
        let falta = almacen.cache.valor?.descartesMemoria ?? [:]
        let filas = (almacen.cache.valor?.descartes ?? [:]).sorted { $0.key < $1.key }
            .map { DescarteFila(id: $0.key, texto: Self.descarteLegible($0.value, falta: falta[$0.key])) }
        if !filas.isEmpty {
            DesplegableBrida(TextosZona02d.t("recomendados.no-caben", "\(FormatoNumeros.entero(filas.count))"),
                             tituloAbierto: TextosZona02d.t("recomendados.ocultar-no-caben")) {
                ListaBrida(filas) { descarte in
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                        IconoPixel(.noCabe).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                        Text(app?.nombreVisibleModelo(descarte.id) ?? descarte.id).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Estilo.espacioGrupo)
                        Text(descarte.texto)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 360, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    @ViewBuilder
    private var notas: some View {
        if let valor = almacen.cache.valor {
            DesplegableBrida(TextosZona02d.t("harness.procedencia"), tituloAbierto: TextosZona02d.t("recomendados.ocultar-procedencia")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(TextosZona02d.t(
                        "recomendados.procedencia-calculo",
                        valor.chip,
                        FormatoNumeros.gib(valor.ramGib),
                        FormatoNumeros.gib(valor.topeParaModelosGib),
                        TextosZona02d.cantidad(
                            valor.evaluados,
                            uno: "recomendados.modelo-evaluado-uno",
                            varios: "recomendados.modelo-evaluado-otros")))
                    if valor.conToken {
                        Text(TextosZona02d.t("recomendados.consulta-cuenta"))
                    }
                    Text(TextosZona02d.t("recomendados.cabe-explicacion", "\(FormatoNumeros.gib(valor.topeParaModelosGib))"))
                }
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Traduce el estado crudo del trabajo de refresco a una etiqueta legible.
    static func estadoTrabajoLegible(_ estado: String) -> String {
        switch estado {
        case "aceptado": return TextosZona02d.t("motores.benchmarks.fase-aceptado")
        case "ejecutando": return TextosZona02d.t("motores.benchmarks.fase-ejecutando")
        case "completado": return TextosZona02d.t("estudio.musica.completado")
        case "fallido": return TextosZona02d.t("motores.pruebas.estado-fallido")
        case "cancelando": return TextosZona02d.t("estudio.video.cancelando")
        case "cancelado": return TextosZona02d.t("estudio.musica.cancelado")
        case "error": return TextosZona02d.t("comun.error")
        default: return estado
        }
    }

    // MARK: - Refresco

    @ViewBuilder
    private var trabajoRefresco: some View {
        if let trabajo = almacen.trabajo {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(trabajo.esTerminal ? TextosZona02d.t("recomendados.ultimo-refresco") : TextosZona02d.t("recomendados.refresco-en-curso"))
                FilaClaveValor(TextosZona02d.t("harness.columna-estado"),
                               Self.estadoTrabajoLegible(trabajo.estado), anchoClave: 96)
                if let progreso = trabajo.progreso, progreso.unidad != nil {
                    let hechos = progreso.hechos.map(FormatoNumeros.entero) ?? "…"
                    let total = progreso.total.map(FormatoNumeros.entero) ?? "…"
                    FilaClaveValor(TextosZona02d.t("recomendados.avance"),
                                   TextosZona02d.t("modalidad.de", hechos, total,
                                                   progreso.unidad.map { PalabrasServicio.unidad($0) }
                                                       ?? TextosZona02d.t("recomendados.llamadas")),
                                   anchoClave: 96)
                }
                if let red = trabajo.red {
                    let peticiones = red.peticionesEstimadas.map {
                        TextosZona02d.t("recomendados.peticiones-estimadas", FormatoNumeros.entero($0))
                    } ?? TextosZona02d.t("recomendados.peticiones-sin-estimar")
                    let proveedores = red.proveedores.isEmpty
                        ? TextosZona02d.t("recomendados.sin-proveedores")
                        : red.proveedores.joined(separator: ", ")
                    FilaClaveValor(TextosZona02d.t("motores.instalacion.red"),
                                   red.usa
                                       ? TextosZona02d.t("comun.formato-dos-partes", proveedores, peticiones)
                                       : TextosZona02d.t("recomendados.no-usa-red"),
                                   anchoClave: 96)
                }
                if trabajo.leeLlavero {
                    Text(TextosZona02d.t("recomendados.usa-llavero"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                if let error = trabajo.error {
                    Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Estilo.espacioControl) {
                    if trabajo.esTerminal {
                        Button(TextosZona02d.t("recomendados.refrescar-de-nuevo")) { pedirRefresco() }
                            .deshabilitadaPorCondicion(.refrescarRecomendaciones)
                    } else {
                        Button(TextosZona02d.t("motores.instalacion.consultar-estado")) { Task { await almacen.consultarTrabajo() } }
                        if trabajo.cancelable {
                            Button(TextosZona02d.t("comun.cancelar")) { Task { await almacen.cancelarTrabajo() } }
                        }
                    }
                }
                ReglaBrida().padding(.top, Estilo.espacioControl)
            }
            .accessibilityElement(children: .contain)
        }
        if let error = almacen.errorRefresco {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(ErrorLegible.legible(error)).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(TextosZona02d.t("recomendados.error-refresco", "\(ErrorLegible.legible(error))"))
        }
    }
}

/// Recomendación de embeddings por modalidad: lo que el benchmark de recall
/// midió en este Mac. Solo lectura de la caché; si la caché es anterior y no trae
/// el campo, el módulo no aparece y la lista queda como estaba. Aquí no se recalcula nada.
/// Es un struct propio para que el cableado de la vista tenga prueba.
struct ModuloRecomendacionEmbeddings: View {
    let rec: RecomendacionEmbeddings

    init(rec: RecomendacionEmbeddings) {
        self.rec = rec
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            Text(TextosBrida.texto("recomendados.embeddings.titulo",
                                   respaldo: "Para buscar por significado"))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            ForEach(RecomendacionEmbeddings.ordenModalidades, id: \.self) { mod in
                if let fila = rec.modalidades[mod] {
                    filaEmbeddings(mod: mod, fila: fila)
                }
            }
        }
    }

    private func filaEmbeddings(mod: String, fila: ModalidadRecomendacionEmbeddings) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(VistaRecomendados.tituloModalidadEmbeddings(mod))
                    .font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto)
                Text(VistaRecomendados.metricasEmbeddings(fila.metricas ?? fila.baselineMetricas)
                     ?? TextosBrida.texto("recomendados.embeddings.sin-comparar",
                                          respaldo: "Funciona bien. Todavía no se ha comparado con otros en este Mac."))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: Estilo.espacioMicro) {
                if let modelo = fila.recomendado?.modelo {
                    Text(NombreModelo.presentable(modelo))
                        .font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto)
                }
                Text(VistaRecomendados.estadoEmbeddings(fila.cambio))
                    .font(Estilo.procedencia)
                    .foregroundStyle(fila.cambio == true ? Estilo.estadoActivo : Estilo.textoSecundario)
            }
        }
        .padding(.vertical, Estilo.espacioMicro)
        .accessibilityElement(children: .combine)
    }
}
