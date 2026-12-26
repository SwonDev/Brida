//
//  VistaAlmacenamiento+Limpieza.swift — «Qué puedes liberar»
//
//  Una lista por espacio que se gana, con una línea por modelo o motor: qué es, qué se pierde y cómo se vuelve a
//  tener. La persona marca, ve qué va a pasar y confirma; al acabar se dice lo liberado de verdad, medido en el
//  disco. Rutas y motivos del servicio, al desplegar cada línea.
//

import GestorModelosCore
import SwiftUI

// MARK: - Escala de tipos de elemento

/// Etiquetas y tintes honestos de cada tipo. Los tipos desconocidos caen en
/// una etiqueta que no invento.
enum EscalaTipoLimpieza {
    static func etiqueta(_ tipo: String) -> String {
        switch tipo {
        case "duplicado": return TextosZona02d.t("almacenamiento.duplicados")
        case "sin_uso", "huerfano_repo_hf", "huerfano_ollama": return TextosZona02d.t("almacenamiento.sin-uso")
        case "descarga_a_medias": return TextosZona02d.t("almacenamiento.descargas-a-medias")
        case "anterior_actualizacion", "revision_antigua": return TextosZona02d.t("almacenamiento.version-anterior")
        case "blob_sin_repo": return TextosZona02d.t("almacenamiento.blobs-sin-repo")
        case "carpeta_vacia": return TextosZona02d.t("almacenamiento.carpetas-vacias")
        case "huerfano_carpeta": return TextosZona02d.t("almacenamiento.carpetas-huerfanas")
        case "capas_sin_manifiesto": return TextosZona02d.t("almacenamiento.capas-sin-manifiesto")
        case "motor": return TextosZona02d.t("espacio.tipo-motor")
        case "version_anterior_motor": return TextosZona02d.t("espacio.tipo-version")
        case "cache_paquetes", "cache_runtime": return TextosZona02d.t("espacio.tipo-cache")
        case "conversaciones": return TextosZona02d.t("espacio.tipo-conversaciones")
        default: return tipo
        }
    }
}

/// Lo elegido, con la huella que lo ata a la confirmación.
struct PendienteLimpieza: Identifiable {
    let huella: String
    let elementos: [ElementoLimpiezaContrato]
    let bytes: Int
    let papelera: Bool
    let destino: String?
    var id: String { huella }
}

// MARK: - Panel principal

struct VistaLimpieza: View {
    @Environment(AlmacenLimpieza.self) private var almacen
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }
    @State private var pendiente: PendienteLimpieza?
    @State private var verTodos = false
    @State private var verIntocables = false
    /// Líneas desplegadas, con sus archivos a la vista.
    @State private var abiertos: Set<String> = []
    /// Aún se está leyendo el disco: un «nada que limpiar» todavía no es una respuesta.
    let midiendo: Bool
    /// Ruta cuyo contenido se pidió quitar desde otra parte de la sección.
    @Binding var pedido: String?
    let alLiberar: () -> Void

    /// Lo que se ve sin desplegar: con el orden por tamaño, casi todo el espacio está aquí.
    private static let primeros = 6
    /// El sitio de la cifra y tres filas, la primera vez que se abre.
    private static var altoInicial: CGFloat { Estilo.escalado(200) }
    /// Todo leído y nada desplegado por la persona.
    private var asentado: Bool {
        almacen.fase == .listo && almacen.modelos == .hecha && abiertos.isEmpty && !verTodos && !verIntocables
    }

    private var respuesta: RespuestaLimpiezaPreparar? { almacen.respuesta }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            PanelBrida(titulo: TextosZona02d.t("espacio.optimizar"), detalle: TextosZona02d.t("espacio.optimizar-detalle")) {
                if let ejecucion = almacen.ejecucion { resultado(ejecucion) }
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) { contenido }
                    .altoRecordado("limpieza", inicial: Self.altoInicial, asentado: asentado,
                                   suelto: almacen.ejecucion != nil)
            }
            panelBuscarDuplicados
        }
        .task(id: almacen.fase == .inicial) {
            if almacen.fase == .inicial { await LecturaAlEntrar.leer(almacen) { await almacen.cargar(porPartes: true) } }
        }
        .task {
            // Lo que se propuso la última vez se ve ya; por si algo cambió fuera, se vuelve a mirar detrás.
            guard almacen.fase != .inicial, almacen.fase != .cargando else { return }
            await LecturaAlEntrar.leer(almacen) { await almacen.cargar(conservandoResultado: true) }
        }
        .onAppear { almacen.reeniciarObservadorSiActivo() }
        .onDisappear { almacen.detenerObservador() }
        .onChange(of: pedido) { _, ruta in
            guard let ruta else { return }
            pedido = nil
            Task {
                if !almacen.elegirSolo(ruta: ruta) {
                    await almacen.cargar(conservandoResultado: true)
                    guard almacen.elegirSolo(ruta: ruta) else { return }
                }
                await preparar()
            }
        }
        .hojaBrida(item: $pendiente, titulo: TextosZona02d.t("espacio.confirmar-titulo"), anchoMaximo: 640) { hojaLimpieza($0) }
    }

    // MARK: Lista

    @ViewBuilder
    private var contenido: some View {
        switch almacen.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02d.t("espacio.optimizar-cargando"), forma: .lineas)
        case .fallo(let motivo):
            EstadoSinDatos(titulo: TextosZona02d.t("espacio.optimizar-error"), causa: motivo, esError: true) {
                Task { await almacen.cargar(porPartes: true) }
            }
        case .vacio where midiendo:
            EstadoCargando(seccion: TextosZona02d.t("almacenamiento.midiendo"), forma: .lineas)
        case .vacio:
            EstadoSinDatos(titulo: TextosZona02d.t("espacio.optimizar-vacio"),
                           causa: TextosZona02d.t("espacio.optimizar-vacio-causa"), esError: false,
                           accion: TextosZona02d.t("novedades-x.releer")) { Task { await almacen.cargar() } }
        case .listo:
            lista
            // Lo que aún se mira ocupa la línea de lo que no se quita, que sale cuando se sabe.
            if almacen.modelos == .mirando { modelos } else { modelos; intocables }
        }
    }

    private var lista: some View {
        let todos = almacen.gruposQuitables
        let visibles = verTodos ? todos : Array(todos.prefix(Self.primeros))
        return VStack(alignment: .leading, spacing: 0) {
            if !todos.isEmpty {
                barraAccion.padding(.bottom, Estilo.espacioGrupo)
            } else {
                Text(TextosZona02d.t("espacio.optimizar-vacio")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            ForEach(visibles) { grupo in
                ReglaBrida()
                filaGrupo(grupo)
            }
            if !visibles.isEmpty { ReglaBrida() }
            if todos.count > Self.primeros {
                Button(verTodos ? TextosZona02d.t("espacio.ver-menos")
                                : TextosZona02d.t("espacio.ver-resto", FormatoNumeros.entero(todos.count - Self.primeros))) {
                    verTodos.toggle()
                }
                .buttonStyle(.bridaSecundario)
                .padding(.top, Estilo.espacioGrupo)
            }
        }
    }

    /// Lo que Brida ha encontrado y no quita: se cuenta, pero no estorba a lo que sí se puede hacer.
    @ViewBuilder
    private var intocables: some View {
        let grupos = almacen.gruposIntocables
        if !grupos.isEmpty {
            DesplegableBrida(TextosZona02d.cantidad(grupos.count, uno: "espacio.intocable-uno", varios: "espacio.intocable-otros"),
                             recordado: $verIntocables, secundario: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(grupos) { grupo in
                        ReglaBrida()
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                            textos(grupo)
                            Spacer(minLength: 0)
                            Text(FormatoNumeros.bytes(siSeSabe: grupo.bytes)).font(Estilo.mono(12)).monospacedDigit()
                                .foregroundStyle(Estilo.textoSecundario).fixedSize()
                        }
                        .padding(.vertical, Estilo.espacioControl)
                        .tooltipBrida(grupo.primero.ruta.abreviandoCarpetaPersonal)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    /// Mirar quién usa cada modelo tarda unos segundos; lo demás ya se puede elegir.
    @ViewBuilder
    private var modelos: some View {
        switch almacen.modelos {
        case .hecha: EmptyView()
        case .mirando:
            HStack(spacing: Estilo.espacioControl) {
                BarraCapacidad(fraccion: 1, tinte: Estilo.acento, altura: 4).frame(width: 48).pulsoEsqueleto()
                    .accessibilityHidden(true)
                Text(TextosZona02d.t("espacio.modelos-mirando")).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            }
        case .fallo(let motivo):
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                error(TextosZona02d.t("espacio.modelos-sin-mirar", motivo))
                Button(TextosZona02d.t("comun.reintentar")) { Task { await almacen.mirarModelos() } }
                    .buttonStyle(.bridaSecundario)
            }
        }
    }

    private func filaGrupo(_ grupo: GrupoLimpieza) -> some View {
        let elegidos = almacen.elegidos(de: grupo), abierto = abiertos.contains(grupo.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                Button { almacen.alternar(grupo) } label: {
                    HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                            IconoPixel(elegidos > 0 ? .casillaMarcada : .casillaVacia)
                                .foregroundStyle(elegidos == grupo.elementos.count ? Estilo.acento : Estilo.textoSecundario)
                                .accessibilityHidden(true)
                            textos(grupo)
                        }
                        Spacer(minLength: Estilo.espacioGrupo)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(FormatoNumeros.bytes(siSeSabe: grupo.bytes))
                                .font(Estilo.mono(13)).monospacedDigit().foregroundStyle(Estilo.texto)
                            if let vuelta = PresentacionLimpieza.comoVuelve(grupo.primero) {
                                Text(vuelta).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).multilineTextAlignment(.trailing)
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(elegidos > 0 ? .isSelected : [])
                Button {
                    if abierto { abiertos.remove(grupo.id) } else { abiertos.insert(grupo.id) }
                } label: {
                    IconoPixel(abierto ? .desplegableAbierto : .desplegableCerrado)
                        .foregroundStyle(Estilo.textoSecundario).padding(Estilo.espacioMicro)
                }
                .buttonStyle(EstiloBotonPlanoBrida())
                .tooltipBrida(abierto ? ContratoUX.menosDetalles : ContratoUX.masDetalles)
                .accessibilityLabel(TextosZona02d.t("voz.texto-2", grupo.nombre, abierto ? ContratoUX.menosDetalles : ContratoUX.masDetalles))
            }
            .padding(.vertical, Estilo.espacioControl)
            if abierto { archivos(grupo) }
        }
    }

    private func textos(_ grupo: GrupoLimpieza) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(grupo.nombre)
                .font(Estilo.mono(13))
                .foregroundStyle(grupo.ejecutable ? Estilo.texto : Estilo.textoCuerpo)
                .lineLimit(1).truncationMode(.middle)
            Text(PresentacionLimpieza.queEs(grupo))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if grupo.ejecutable, let pierde = grupo.primero.pierde {
                Text(pierde)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Archivo a archivo, con su ruta y lo que dijo el servicio. Se puede elegir solo uno.
    private func archivos(_ grupo: GrupoLimpieza) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(grupo.elementos, id: \.id) { elemento in
                let elegido = almacen.seleccion.contains(elemento.id)
                Button { almacen.alternarSeleccion(id: elemento.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                        IconoPixel(elegido ? .casillaMarcada : .casillaVacia)
                            .foregroundStyle(elegido ? Estilo.acento : Estilo.textoSecundario)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(elemento.ruta.abreviandoCarpetaPersonal).font(Estilo.codigo(11)).foregroundStyle(Estilo.textoCuerpo)
                                .lineLimit(1).truncationMode(.middle)
                            if let motivo = elemento.motivo {
                                Text(PresentacionLimpieza.frase(motivo)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                        Text(FormatoNumeros.bytes(siSeSabe: elemento.bytes)).font(Estilo.procedencia).monospacedDigit()
                            .foregroundStyle(Estilo.textoCuerpo).fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(elegido ? .isSelected : [])
            }
        }
        .padding(.leading, 28)
        .padding(.bottom, Estilo.espacioGrupo)
    }

    // MARK: Acción

    /// Cuánto hay y el botón, arriba: que la lista crezca no lo mueve de sitio.
    private var barraAccion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(FormatoNumeros.bytes(siSeSabe: respuesta?.bytesRecuperables))
                        .font(Estilo.tituloVista).foregroundStyle(Estilo.texto).monospacedDigit().lineLimit(1)
                    Text(TextosZona02d.t("espacio.puedes-liberar")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if !almacen.seleccion.isEmpty, !almacen.ejecutandoLimpieza {
                    Button(TextosZona02d.t("almacenamiento.vaciar-seleccion")) { almacen.limpiarSeleccion() }
                        .buttonStyle(.bridaSecundario)
                }
                Button(textoBoton) { Task { await preparar() } }
                    .buttonStyle(almacen.seleccion.isEmpty ? .bridaSecundario : .bridaPrimario)
                    .disabled(almacen.seleccion.isEmpty || almacen.faseSeleccion == .preparando || almacen.ejecutandoLimpieza)
                    .tooltipBrida(almacen.seleccion.isEmpty ? TextosZona02d.t("espacio.liberar-nada") : nil)
            }
            if case .fallo(let motivo) = almacen.faseSeleccion { error(motivo) }
            if let motivo = almacen.ejecucionErrorTexto { error(motivo) }
        }
    }

    private func error(_ texto: String) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
    }

    private var textoBoton: String {
        if almacen.ejecutandoLimpieza { return TextosZona02d.t("espacio.liberando") }
        if almacen.faseSeleccion == .preparando { return TextosZona02d.t("espacio.preparando") }
        guard !almacen.seleccion.isEmpty else { return TextosZona02d.t("espacio.liberar") }
        return TextosZona02d.t("espacio.liberar-cuenta", FormatoNumeros.bytes(almacen.bytesSeleccionados))
    }

    // MARK: Resultado

    private func resultado(_ ejecucion: RespuestaLimpiezaEjecutar) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ForEach(Array(PresentacionLimpieza.resultado(ejecucion, balance: almacen.balanceEjecucion).enumerated()), id: \.offset) {
                    Text($1).font($0 == 0 ? Estilo.cuerpo : Estilo.ayuda)
                        .foregroundStyle($0 == 0 ? Estilo.texto : Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button(TextosZona02d.t("almacenamiento.ocultar-resultado")) { almacen.limpiarEjecucion() }
                .buttonStyle(.bridaSecundario)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Buscar duplicados

    private var panelBuscarDuplicados: some View {
        PanelBrida(titulo: TextosZona02d.t("almacenamiento.duplicados"), detalle: TextosZona02d.t("almacenamiento.duplicados-detalle")) {
            Button(tituloTrabajo) { Task { await almacen.buscarDuplicados() } }
                .buttonStyle(.bridaSecundario)
                .disabled(trabajoActivo)
                .tooltipBrida(TextosZona02d.t("almacenamiento.busca-repetidos", "\(almacenamiento.en)"))
        } contenido: {
            if almacen.trabajo != nil || almacen.trabajoErrorTexto != nil { trabajoEstado }
        }
    }

    private var tituloTrabajo: String {
        guard let t = almacen.trabajo else { return TextosZona02d.t("almacenamiento.buscar-duplicados") }
        if AlmacenLimpieza.esTerminal(t.estado) { return TextosZona02d.t("almacenamiento.verificar-de-nuevo") }
        return TextosZona02d.t("almacenamiento.duplicados-en-curso")
    }

    private var trabajoActivo: Bool {
        guard let t = almacen.trabajo else { return false }
        return !AlmacenLimpieza.esTerminal(t.estado)
    }

    @ViewBuilder
    private var trabajoEstado: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let t = almacen.trabajo {
                HStack(alignment: .center, spacing: 8) {
                    InsigniaBrida(textoEstado(t),
                                  tono: t.estado == .completado ? .activo : .trabajando)
                    if let progreso = t.progreso, let total = progreso.total, total > 0,
                       let hechos = progreso.hechos {
                        BarraCapacidad(fraccion: Double(hechos) / Double(total),
                                       tinte: Estilo.estadoTrabajando, altura: 5,
                                       etiquetaAccesible: TextosZona02d.t("almacenamiento.progreso-limpieza"))
                            .frame(width: 120)
                        Text("\(FormatoNumeros.entero(hechos))/\(FormatoNumeros.entero(total)) \(progreso.unidad ?? "")")
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    if t.cancelable {
                        Button(TextosZona02d.t("comun.cancelar")) { Task { await almacen.cancelarDuplicados() } }
                            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    }
                }
            }
            // El fallo de una consulta puede coexistir con un trabajo creado:
            // mostrarlo solo en la rama `else` lo ocultaba.
            if let motivo = almacen.trabajoErrorTexto {
                Text(motivo)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func textoEstado(_ t: JobLimpieza) -> String {
        switch t.estado {
        case .aceptado: return TextosZona02d.t("motores.benchmarks.fase-aceptado")
        case .ejecutando: return TextosZona02d.t("motores.pruebas.en-curso")
        case .completado: return TextosZona02d.t("voz.terminado")
        case .fallido: return TextosZona02d.t("motores.pruebas.estado-fallido")
        case .cancelando: return TextosZona02d.t("estudio.video.cancelando")
        case .cancelado: return TextosZona02d.t("estudio.musica.cancelado")
        case .error: return TextosZona02d.t("comun.error")
        }
    }

    // MARK: Hoja de confirmación

    private func hojaLimpieza(_ item: PendienteLimpieza) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    ForEach(GrupoLimpieza.agrupar(item.elementos)) { grupo in
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                            textos(grupo)
                            Spacer(minLength: 0)
                            Text(FormatoNumeros.bytes(siSeSabe: grupo.bytes)).font(Estilo.mono(12)).monospacedDigit()
                                .foregroundStyle(Estilo.textoEnfasis).fixedSize()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .barrasBrida()
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
            ReglaBrida()
            Text(item.destino ?? (item.papelera
                 ? TextosZona02d.t("almacenamiento.mover-papelera-aviso", "\(almacenamiento.en)")
                 : TextosZona02d.t("almacenamiento.borrado-definitivo-aviso")))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02d.t("comun.cancelar"), role: .cancel) { pendiente = nil }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                Button(TextosZona02d.t("espacio.liberar-cuenta", FormatoNumeros.bytes(item.bytes))) {
                    pendiente = nil
                    Task { await liberar(item) }
                }
                .buttonStyle(item.papelera ? .bridaPrimario : EstiloBotonBrida(tipo: .destructivo))
            }
        }
        .padding(Estilo.margenContenido)
        .accessibilityElement(children: .contain)
    }

    // MARK: Acciones

    private func liberar(_ item: PendienteLimpieza) async {
        await almacen.ejecutarLimpieza(confirmacion: .trasClicExplicito(
            accion: AccionFirmableBrida.limpiezaEjecutar.rawValue, huella: item.huella))
        guard almacen.ejecucion != nil else { return }
        await almacen.cargar(conservandoResultado: true)
        alLiberar()
    }

    private func preparar() async {
        await almacen.prepararSeleccion()
        guard almacen.faseSeleccion == .listo, let preparada = almacen.preparacionSeleccion,
              let huella = preparada.confirmacion?.huella, let papelera = preparada.papelera else { return }
        pendiente = PendienteLimpieza(
            huella: huella,
            elementos: preparada.seleccion?.elementos
                ?? preparada.elementos.filter { almacen.seleccion.contains($0.id) },
            bytes: preparada.seleccion?.bytes ?? almacen.bytesSeleccionados,
            papelera: papelera, destino: preparada.seleccion?.destino)
    }
}

/// Lo que se dice de cada elemento y de lo que se consiguió. Sin vista, para poder probarlo.
enum PresentacionLimpieza {
    static func nombre(_ elemento: ElementoLimpiezaContrato) -> String {
        elemento.modeloId.map { PresentacionEvento.nombreDeModelo(nombre: elemento.nombre, id: $0) }
            ?? PresentacionEvento.motorPresentado(elemento.motor) ?? elemento.nombre.map(NombreModelo.sinEtiquetas)
            ?? modeloDeHuggingFace(en: elemento.ruta) ?? elemento.motivo.flatMap(modeloDeHuggingFace)
            ?? URL(fileURLWithPath: elemento.ruta).lastPathComponent
    }

    /// Hugging Face guarda cada modelo en `models--organización--nombre`, y las revisiones y los archivos por su huella: el
    /// nombre está en la carpeta o, si el archivo ya no es de ninguna, en el motivo.
    private static func modeloDeHuggingFace(en texto: String) -> String? {
        guard let tramo = texto.range(of: #"models--[A-Za-z0-9._-]+"#, options: .regularExpression) else { return nil }
        let partes = texto[tramo].components(separatedBy: "--")
        return partes.count > 2 ? NombreModelo.visible(partes.dropFirst(2).joined(separator: "--")).nombre : nil
    }

    /// Qué es y cuándo se usó por última vez o, si no se puede quitar, por qué.
    static func queEs(_ elemento: ElementoLimpiezaContrato) -> String { queEs(tipo: elemento.tipo, elementos: [elemento]) }
    static func queEs(_ grupo: GrupoLimpieza) -> String { queEs(tipo: grupo.tipo, elementos: grupo.elementos) }

    private static func queEs(tipo: String, elementos: [ElementoLimpiezaContrato]) -> String {
        let elemento = elementos[0]
        if let motivo = elemento.motivoNoEjecutable { return frase(motivo) }
        let uso = TextosEspacio.fecha(elemento.ultimoUso).map { TextosZona02d.t("espacio.uso-hace", $0) }
        let queEs = conPalabras(tipo, cuantos: elementos.count) ?? elemento.motivo.map(frase) ?? EscalaTipoLimpieza.etiqueta(tipo)
        return [queEs, uso].compactMap { $0 }.joined(separator: " · ")
    }

    /// Los restos que el servicio describe con palabras de dentro (repositorios, revisiones, capas) se cuentan aquí
    /// con las de todos. Lo demás ya llega dicho.
    private static func conPalabras(_ tipo: String, cuantos: Int) -> String? {
        let clave: String
        switch tipo {
        case "descarga_a_medias": clave = "espacio.es-a-medias"
        case "blob_sin_repo": clave = "espacio.es-de-borrado"
        case "revision_antigua", "anterior_actualizacion": clave = "espacio.es-anterior"
        case "capas_sin_manifiesto": clave = "espacio.es-de-ollama"
        case "carpeta_vacia": clave = "espacio.es-vacia"
        case "huerfano_carpeta": clave = "espacio.es-sin-dueno"
        case "huerfano_repo_hf", "huerfano_ollama": clave = "espacio.es-sin-usar"
        case "duplicado": clave = "espacio.es-duplicado"
        default: return nil
        }
        return TextosZona02d.t(clave, FormatoNumeros.entero(cuantos))
    }

    /// Una frase del servicio: sin identificadores y con mayúscula.
    static func frase(_ texto: String) -> String { capitalizaPrimera(TextoLegible.limpiar(texto)) }

    static func comoVuelve(_ elemento: ElementoLimpiezaContrato) -> String? {
        switch elemento.recuperable {
        case "solo": TextosZona02d.t("espacio.recuperar-solo")
        case "papelera": TextosZona02d.t("espacio.recuperar-papelera")
        case "descarga": TextosZona02d.t("espacio.recuperar-descarga")
        case "no": TextosZona02d.t("espacio.recuperar-no")
        default: nil
        }
    }

    static func resultado(_ ejecucion: RespuestaLimpiezaEjecutar, balance: BalanceLimpieza?) -> [String] {
        var frases: [String] = []
        if let liberados = ejecucion.liberados, liberados > 0 || (ejecucion.enPapelera ?? 0) == 0 {
            frases.append(TextosZona02d.t("espacio.liberados", FormatoNumeros.bytes(liberados)))
        }
        if let enPapelera = ejecucion.enPapelera, enPapelera > 0 {
            frases.append(TextosZona02d.t("espacio.en-papelera", FormatoNumeros.bytes(enPapelera)))
        }
        let esperan = (ejecucion.esperan ?? []).compactMap(\.nombre).map(NombreModelo.sinEtiquetas)
        if !esperan.isEmpty { frases.append(TextosZona02d.t("espacio.esperan", TextosZona02d.lista(esperan))) }
        if esperan.isEmpty, balance?.estado == .discrepante, let anunciado = balance?.anunciado {
            frases.append(TextosZona02d.t("espacio.liberados-menos", FormatoNumeros.bytes(anunciado)))
        }
        frases += (ejecucion.omitidos ?? []).map {
            TextosZona02d.t("espacio.omitido", NombreModelo.sinEtiquetas($0.nombre ?? $0.id), TextoLegible.limpiar($0.motivo))
        }
        return frases
    }
}
