//
//  InicioGaleria.swift — Inicio, de un vistazo
//
//  Una idea arriba: el modelo que tienes listo y qué hacer con él. Debajo, si el Mac va bien (memoria, disco y
//  salud, una palabra y una barra cada uno), lo que está pasando solo si pasa algo, y lo que se puede retomar. El
//  motor, el contexto, la velocidad, las gráficas y la lista de comprobaciones viven en «Más detalles».
//
//  Las cifras salen de `DatosPanel` (fuente única) y de los almacenes vivos; lo que no se pudo leer se dice, no se
//  estima, y una acción que falla deja su aviso a la vista.
//

import GestorModelosCore
import SwiftUI

struct InicioGaleria: View {
    let datos: DatosPanel
    let liberacionRAM: EstadoLiberacionRAM
    /// Lo que se ofrece a quien no tiene ningún modelo; nil si ya lo ofrece otra tarjeta de Inicio.
    var elegirPrimerModelo: (() -> Void)?
    let solicitarLiberacionRAM: () -> Void
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?
    @Environment(EstadoSecciones.self) private var estado: EstadoSecciones?
    @Environment(AlmacenDescargas.self) private var descargas: AlmacenDescargas?
    @Environment(GestorVentanasFicha.self) private var gestorFichas: GestorVentanasFicha?
    @Environment(PanelGlobal.self) private var panel: PanelGlobal?
    @Environment(\.openWindow) private var openWindow
    @State private var ancho: CGFloat = 1100
    /// Lo reciente para retomar: última generación y último chat guardados.
    @State private var recientes = RecientesInicio()
    @State private var salud = LecturaCentroSalud()
    @AppStorage("b4.inicio.detalle") private var conDetalle = false

    /// Dos columnas solo si cada una conserva un ancho de lectura cómodo.
    static func dosColumnas(ancho: CGFloat) -> Bool { ancho / Estilo.escalaLetra >= 860 }

    var body: some View {
        PorPiezas(espacio: Estilo.espacioTarjeta) {
            switch datos.modelos {
            case .leidos(let filas) where !filas.isEmpty: protagonista
            case .fallida(let causa): modelosSinLeer(causa)
            case .leidos: if let elegirPrimerModelo { sinModelos(elegirPrimerModelo) }
            case .leyendo: EmptyView()
            }
            if hayAlgoAhora { ahora }
            tuMac
            if saludPideAtencion { VistaCentroSalud(lectura: salud) }
            pareja(modelosVisibles.isEmpty ? nil : listaModelos, recientes.vacio ? nil : retomar)
            DesplegableBrida(ContratoUX.masDetalles, recordado: $conDetalle, sangria: 0, tituloAbierto: ContratoUX.menosDetalles) {
                detalles
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        // «Retomar» sale con lo de la última visita: aparecer después empujaba lo que hay debajo.
        .onAppear {
            if let vistos = estado?.memoria.recientes { recientes = vistos }
            salud.arrancar(almacen, memoria: estado?.memoria)
        }
        .task { await cargarRecientes() }
        .task(id: salud.esperandoDesde) { await salud.esperarRevision(almacen) }
    }

    /// Cada columna a su altura: lo técnico no se estira para igualarse.
    @ViewBuilder
    private var detalles: some View {
        let izquierda = VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            tecnico
            if !saludPideAtencion { VistaCentroSalud(lectura: salud) }
        }
        .fixedSize(horizontal: false, vertical: true)
        if Self.dosColumnas(ancho: ancho) {
            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                izquierda.frame(maxWidth: .infinity)
                capacidad.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
            }
        } else {
            izquierda
            capacidad
        }
    }

    /// Dos paneles lado a lado si caben; uno solo ocupa todo el ancho.
    @ViewBuilder
    private func pareja(_ izquierda: (some View)?, _ derecha: (some View)?) -> some View {
        if let izquierda, let derecha, Self.dosColumnas(ancho: ancho) {
            RejillaFilasIguales(minimo: 360, espacio: Estilo.espacioTarjeta, maximoColumnas: 2) {
                izquierda
                derecha
            }
        } else {
            izquierda
            derecha
        }
    }

    // MARK: - El modelo listo

    /// Los que están encendidos y contestan a la persona. Un servicio (búsqueda, clasificación) trabaja para otros.
    private var encendidos: [FilaModelo] {
        datos.filas.filter { $0.estado.estaCargado && !$0.esServicioEnMarcha && Self.conversa($0) }
    }

    /// Hay con quién hablar: un modelo de texto, no una pieza ni un buscador.
    static func conversa(_ fila: FilaModelo) -> Bool {
        fila.ejecucion?.estado != .pieza
            && fila.modalidades.contains { ReglasObjetivoModelo.objetivos(modalidad: $0).contains(.chatear) }
    }

    private var protagonista: some View {
        let listo = encendidos.first
        // Una vez: averiguarlo recorre el inventario entero.
        let preferido = listo == nil ? almacen?.modeloConversacionPreferido : nil
        let fila = listo ?? datos.filas.first { $0.modelo.idBackend == preferido }
            ?? datos.destacado.flatMap { Self.conversa($0) ? $0 : nil } ?? datos.filas.first(where: Self.conversa) ?? datos.destacado
        return PanelBrida {
            if let fila {
                AcomodoProtagonista(estrecho: ancho / Estilo.escalaLetra < 700) {
                    IconoModelo(id: fila.modelo.id, tamano: 56, nombre: fila.modelo.nombre)
                } textos: {
                    Text(nombre(fila)).font(Estilo.mono(28)).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        IconoPixel(listo == nil ? .motores : .aplicado)
                            .foregroundStyle(listo == nil ? Estilo.textoSecundario : Estilo.estadoActivo)
                            .accessibilityHidden(true)
                        Text(Self.situacion(fila, listo: listo != nil, otros: encendidos.dropFirst().map(nombre)))
                            .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } acciones: {
                    if Self.conversa(fila) {
                        Button(TextosZona02d.t("inicio.hablar")) { hablar(con: fila) }
                            .buttonStyle(.bridaPrimario)
                            .accessibilityLabel(TextosZona02d.t("inicio.hablar-con", nombre(fila)))
                    }
                    Button(TextosZona02d.t("inicio.crear")) { ir(a: "estudio") }.buttonStyle(.bridaSecundario)
                    Button(TextosZona02d.t("inicio.abrir-ficha")) { abrirFicha(fila) }
                        .buttonStyle(.bridaSecundario)
                        .disabled(gestorFichas == nil)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sinModelos(_ elegir: @escaping () -> Void) -> some View {
        EnunciadoInicio(titulo: TextosZona02d.t("inicio.sin-modelos-registrados"), frase: TextosZona02d.t("inicio.lectura-sin-modelos")) {
            Button(TextosZona02d.t("inicio.elegir-primer-modelo"), action: elegir).buttonStyle(.bridaPrimario)
        }
    }

    private func modelosSinLeer(_ causa: String) -> some View {
        EnunciadoInicio(titulo: TextosZona02d.t("inventario.sin-inventario"), frase: causa) {
            Button(TextosZona02d.t("comun.reintentar")) { Task { await almacen?.cargarInventario() } }.buttonStyle(.bridaSecundario)
        }
    }

    /// «Listo para contestar. También está encendido Qwen4 35B-A3B.»
    static func situacion(_ fila: FilaModelo, listo: Bool, otros: [String]) -> String {
        guard listo else { return TextosZona02d.t("inicio.apagado") }
        let frase = TextosZona02d.t("inicio.listo")
        guard !otros.isEmpty else { return frase }
        return FormatoNumeros.unirFrases([
            frase, TextosZona02d.t(otros.count == 1 ? "inicio.tambien-uno" : "inicio.tambien-otros", TextosZona02d.lista(otros)),
        ])
    }

    private func hablar(con fila: FilaModelo) {
        AlmacenChatVLM.modeloInicialPendiente = fila.modelo.idBackend
        almacen?.asistente.modeloConversacion = fila.modelo.idBackend
        estado?.abrirAsistente(.vision)
    }

    private func ir(a seccion: String) {
        if let destino = Seccion.todasPorId[seccion] { estado?.seleccionar(destino) }
    }

    // MARK: - Tu Mac

    private var tuMac: some View {
        PanelBrida(titulo: TextosZona02d.t("inicio.tu-mac")) {
            RejillaFilasIguales(minimo: 200, espacio: Estilo.espacioSeccion, maximoColumnas: 3) {
                celda(TextosZona02d.t("comun.memoria"), valor: datos.ramUsada.map { FormatoNumeros.gib($0) },
                      detalle: datos.ramUsada.map {
                          TextosZona02d.t("inicio.en-uso-de", FormatoNumeros.gib(datos.ramTotal), FormatoNumeros.gib(max(0, datos.ramTotal - $0)))
                      } ?? "",
                      fraccion: datos.ramUsada == nil ? nil : datos.fraccionRam,
                      aviso: avisoMemoria)
                celdaDisco
                celdaSalud
            }
            if presion != .normal { botonLiberar }
            resultadoLiberar
        }
    }

    private var presion: PresionMemoria { almacen?.condiciones.salud.presion ?? .normal }

    private var avisoMemoria: (texto: String, tono: Color)? {
        switch presion {
        case .normal: nil
        case .advertencia: (TextosZona02d.t("inicio.memoria-justa"), Estilo.estadoTrabajando)
        case .critica: (TextosZona02d.t("inicio.memoria-llena"), Estilo.estadoError)
        }
    }

    /// El principal. Los demás discos están en Almacenamiento y en «Más detalles».
    @ViewBuilder
    private var celdaDisco: some View {
        let titulo = TextosZona02d.t("inicio.disco")
        if let principal = datos.almacenamientos.first(where: { $0.esTroncal(de: nombreTroncal) }) ?? datos.almacenamientos.first {
            // Lo mismo que la memoria: cuánto se usa, cuánto queda y la barra de lo usado.
            celda(titulo, valor: FormatoNumeros.bytes(max(0, principal.totalBytes - principal.libreBytes)),
                  detalle: TextosZona02d.t("inicio.en-uso-de", FormatoNumeros.bytes(principal.totalBytes), FormatoNumeros.bytes(principal.libreBytes)),
                  fraccion: principal.fraccionOcupada)
        } else if let aviso = datos.avisoAlmacenamiento {
            celda(titulo, valor: nil, detalle: aviso, fraccion: nil)
        } else if datos.discoTotal > 0, !disco.obsoleto {
            celda(titulo, valor: FormatoNumeros.bytes(gib: datos.discoUsado),
                  detalle: TextosZona02d.t("inicio.en-uso-de", FormatoNumeros.bytes(gib: datos.discoTotal), FormatoNumeros.bytes(gib: datos.discoLibre)),
                  fraccion: datos.fraccionDiscoOcupada)
        } else {
            celda(titulo, valor: disco.valor, detalle: disco.detalle, fraccion: datos.fraccionDiscoOcupada,
                  aviso: chipDisco.tono == .activo ? nil : (chipDisco.texto, Estilo.estadoTrabajando))
        }
    }

    private var saludPideAtencion: Bool { salud.presentacion.avisos + salud.presentacion.criticas > 0 || salud.error != nil }

    private var celdaSalud: some View {
        let dato = salud.presentacion, problemas = dato.avisos + dato.criticas
        let titulo = TextosZona02d.t("inicio.salud")
        let cuando = dato.capturado.flatMap(FormatoNumeros.parsearFecha).map {
            TextosZona02d.t("inicio.salud-cuando", MarcaFrescura.antiguedad($0, ahora: almacen?.ahora() ?? .now))
        }
        return Group {
            if salud.error != nil {
                celda(titulo, valor: nil, detalle: TextosZona02d.t("salud.no-se-pudo-leer-la-salud"), fraccion: nil)
            } else if salud.sinMirar {
                celda(titulo, valor: TextosZona02d.t("inicio.salud-sin-mirar"), detalle: TextosZona02d.t("inicio.salud-sin-mirar-detalle"), fraccion: nil)
            } else if dato.filas.isEmpty {
                celda(titulo, valor: TextosZona02d.t("inicio.salud-mirando"), detalle: "", fraccion: nil)
            } else if problemas > 0 {
                celda(titulo, valor: TextosZona02d.cantidad(problemas, uno: "inicio.salud-aviso-uno", varios: "inicio.salud-aviso-otros"),
                      detalle: cuando ?? "", fraccion: nil, icono: (dato.criticas > 0 ? .error : .aviso,
                                                                  dato.criticas > 0 ? Estilo.estadoError : Estilo.estadoTrabajando))
            } else {
                celda(titulo, valor: TextosZona02d.t("inicio.salud-bien"), detalle: cuando ?? "", fraccion: nil,
                      icono: (.aplicado, Estilo.estadoActivo))
            }
        }
    }

    /// Un dato del Mac: su nombre, la cifra, qué significa y, si es una parte de algo, cuánta.
    private func celda(_ titulo: String, valor: String?, detalle: String, fraccion: Double?,
                       aviso: (texto: String, tono: Color)? = nil, icono: (IconoBrida, Color)? = nil) -> some View {
        let cifra = valor ?? TextosZona02d.t("comun.sin-dato")
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro + 2) {
            EtiquetaBrida(titulo)
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                if let icono { IconoPixel(icono.0).foregroundStyle(icono.1).accessibilityHidden(true) }
                Text(cifra).font(Estilo.tituloVista).foregroundStyle(valor == nil ? Estilo.textoSecundario : Estilo.texto)
                    .monospacedDigit().cifraViva(cifra).lineLimit(1).minimumScaleFactor(0.8)
            }
            if let fraccion { BarraCapacidad(fraccion: fraccion, tinte: aviso?.tono ?? Estilo.acento, altura: 4) }
            if !detalle.isEmpty {
                Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let aviso {
                Text(aviso.texto).font(Estilo.ayuda).foregroundStyle(aviso.tono).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private var botonLiberar: some View {
        Button(liberacionRAM.enCurso ? TextosZona02d.t("inicio.liberando") : TextosZona02d.t("inicio.liberar-ram"),
               action: solicitarLiberacionRAM)
            .buttonStyle(.bridaSecundario)
            .disabled(liberacionRAM.enCurso)
            .accessibilityHint(TextosZona02d.t("inicio.pide-confirmacion-antes-de-detener-servicios"))
    }

    @ViewBuilder
    private var resultadoLiberar: some View {
        if liberacionRAM.enCurso {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.enCurso).foregroundStyle(Estilo.acento).accessibilityHidden(true)
                Text(TextosZona02d.t("inicio.liberando-memoria-y-cerrando-procesos-locales"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
        switch liberacionRAM.resultado {
        case .correcto(let mensaje):
            Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoActivo).fixedSize(horizontal: false, vertical: true)
        case .fallo(let mensaje):
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02d.t("inicio.abrir-actividad")) { ir(a: "actividad") }.buttonStyle(.bridaSecundario)
            }
        case nil: EmptyView()
        }
    }

    // MARK: - Lo técnico del modelo

    /// Con qué motor, cuánto contexto y a qué velocidad, y cómo va en los demás motores.
    private var tecnico: some View {
        PanelBrida(titulo: datos.destacado.map(nombre) ?? TextosZona02d.t("comun.modelo")) {
            if let fila = datos.destacado {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(Self.lineaInstrumento(fila))
                        .font(Estilo.valorTarjeta).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .tooltipBrida(DatosPanel.ayudaCriterio(datos.criterioDestacado))
                    Text(fila.resumen.fuente)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                    if let prompt = lineaPrompt {
                        Text(prompt.texto)
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .tooltipBrida(prompt.ayuda)
                    }
                    HStack(spacing: Estilo.espacioControl) {
                        EtiquetaBrida(TextosZona02d.t("inicio.rendimiento"))
                        CeldaRendimiento(resumen: fila.resumen)
                    }
                }
                if !datos.comparativaDestacado.isEmpty {
                    ReglaBrida()
                    EtiquetaBrida(TextosZona02d.t("inicio.por-motor"))
                    porMotor(fila)
                }
            }
        }
    }

    private func nombre(_ fila: FilaModelo) -> String {
        PresentacionEvento.nombreDeModelo(nombre: fila.modelo.nombre, id: fila.modelo.id)
    }

    /// Valor, unidad y estado en una línea: sin repetir «Motor:» ni «Contexto:», y sin huecos por lo que no se sabe.
    /// Una pieza de otro programa no tiene motor: dice de quién es.
    static func lineaInstrumento(_ fila: FilaModelo) -> String {
        if fila.ejecucion?.estado == .pieza, let motivo = PresentacionEjecucion.motivo(fila.ejecucion) { return motivo }
        let rendimiento = PresentacionRendimiento.de(fila)
        return [
            PresentacionEvento.motorPresentado(fila.resumen.motorActual) ?? TextosZona02d.t("inicio.sin-motor"),
            fila.modelo.contextoVisible,
            rendimiento.origen == .sinDato ? nil : rendimiento.linea,
        ].compactMap(\.self).joined(separator: " · ")
    }

    private var lineaPrompt: (texto: String, ayuda: String)? {
        guard let prompt = datos.promptDestacado.first else { return nil }
        var partes: [String] = []
        if let ttft = prompt.ttftS { partes.append(TextosZona02d.t("inicio.primer-token", "\(FormatoNumeros.segundos(ttft))")) }
        if let peticiones = prompt.peticiones {
            partes.append(TextosZona02d.cantidad(peticiones, uno: "inicio.peticion-uno", varios: "inicio.peticion-otros"))
        }
        if let cache = prompt.fraccionConCache {
            partes.append(TextosZona02d.t("inicio.cache", "\(FormatoNumeros.decimal(cache * 100, fraccion: 0...0))"))
        }
        guard !partes.isEmpty else { return nil }
        return (partes.joined(separator: " · "),
                TextosZona02d.t("comun.formato-dos-partes", "\(PresentacionEvento.motorPresentado(prompt.motor) ?? prompt.motor)", "\(prompt.fecha)"))
    }

    /// Benchmarks publicados de todos los motores del modelo.
    private func porMotor(_ fila: FilaModelo) -> some View {
        let maximo = max(1, datos.comparativaDestacado.first?.tokS ?? 1)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(datos.comparativaDestacado, id: \.motor) { rendimiento in
                let actual = rendimiento.motor == fila.resumen.motorActual
                HStack(spacing: Estilo.espacioGrupo) {
                    Text(PresentacionEvento.motorPresentado(rendimiento.motor) ?? rendimiento.motor)
                        .font(Estilo.mono(12))
                        .foregroundStyle(actual ? Estilo.texto : Estilo.textoSecundario)
                        .lineLimit(1)
                        .frame(width: Estilo.escalado(144), alignment: .leading)
                    BarraCapacidad(fraccion: rendimiento.tokS / maximo,
                                   tinte: actual ? Estilo.acento : Estilo.iconoTerciario, altura: 4)
                    Text(rendimiento.texto)
                        .font(Estilo.mono(12))
                        .foregroundStyle(actual ? Estilo.texto : Estilo.textoEnfasis)
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(width: Estilo.escalado(92), alignment: .trailing)
                }
                .tooltipBrida(rendimiento.detalle)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func abrirFicha(_ fila: FilaModelo) {
        gestorFichas?.abrir(IdFichaModelo(origen: .inventario, id: fila.modelo.id,
                                          titulo: fila.modelo.nombreVisible))
    }

    // MARK: - Ahora: trabajo vivo y avisos

    private var descargasActivas: [Descarga] {
        guard let descargas else { return [] }
        return descargas.cola.filter { !esEstadoTerminal($0.estado) }.prefix(2).map { $0 }
    }

    /// Aviso de «Ahora» ya legible: qué pasa y cuándo, en la hora de este Mac.
    struct AvisoAhora: Identifiable, Equatable {
        let id: Int
        let texto: String
        let fecha: String
        let esError: Bool
        /// A dónde lleva su botón; nil si es un suceso que ya pasó y no hay nada que hacer.
        var destino: DestinoAviso?
    }

    /// Los dos avisos más recientes sin repetir texto. Los ids del registro pueden llegar tapados e iguales:
    /// la fila se identifica por su orden.
    /// Los del vigilante llevan el mismo botón que en la barra y en Avisos: el que resuelve lo que cuentan.
    static func avisosAhora(_ alertas: [EventoActividad], vigilante: DatosVigilante? = nil) -> [AvisoAhora] {
        let vivos = Dictionary((vigilante?.avisosDetallados ?? []).map { ($0.id, $0) }, uniquingKeysWith: { uno, _ in uno })
        var vistos = Set<String>()
        return alertas.filter { $0.severidad != .info }
            .map { (evento: $0, texto: TextoLegible.limpiar(
                PresentacionEvento.resumen($0.resumen, tipo: $0.tipo, id: $0.id))) }
            .filter { vistos.insert($0.texto).inserted }
            .prefix(2).enumerated()
            .map { AvisoAhora(id: $0.offset, texto: $0.element.texto,
                              fecha: FormatoNumeros.fecha(texto: $0.element.evento.fecha),
                              esError: $0.element.evento.severidad == .error,
                              destino: vivos[$0.element.evento.id].map(destino)) }
    }

    /// Las rutas las repara Brida sola: desde aquí se va a ver cómo va.
    private static func destino(_ aviso: AvisoVigilante) -> DestinoAviso {
        let destino = DestinoAviso(clave: aviso.id, accion: aviso.accion)
        return destino.enlace == nil ? .avisos : destino
    }

    private func resolver(_ destino: DestinoAviso) {
        guard let estado, let enlace = destino.enlace else { return }
        EnlaceBridaEnrutador.enrutar(enlace.absoluteString, estado: estado, panel: panel ?? PanelGlobal(), gestor: gestorFichas,
                                     arreglar: { almacen?.abrirReparacion(instancia: $0) })
    }

    private var alertasVivas: [AvisoAhora] {
        Self.avisosAhora(almacen?.inicio.valor?.alertas ?? [], vigilante: almacen?.inicio.valor?.vigilante)
    }

    private var ahora: some View {
        PanelBrida(titulo: TextosZona02d.t("inicio.ahora")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if let aviso = avisoActual {
                    filaAviso(aviso.texto, esError: aviso.esError)
                }
                ForEach(descargasActivas, id: \.id) { descarga in
                    filaDescarga(descarga)
                }
                ForEach(alertasVivas) { aviso in
                    filaAviso(aviso.texto, esError: aviso.esError, fecha: aviso.fecha, destino: aviso.destino)
                }
                // Volver a leer solo arregla lo que no se pudo leer.
                if avisoActual != nil {
                    HStack(spacing: Estilo.espacioControl) {
                        Button(TextosZona02d.t("comun.reintentar")) { releer() }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(TextosZona02d.t("inicio.vuelve-a-leer-el-estado-del"))
                        if descargas?.avisoTransferencia != nil {
                            Button(TextosZona02d.t("comun.cerrar")) { descargas?.avisoTransferencia = nil }
                                .buttonStyle(.bridaSecundario)
                                .accessibilityLabel(TextosZona02d.t("inicio.cerrar-el-aviso-de-transferencia"))
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Sin nada que contar, «Ahora» no sale: un panel para decir que no pasa nada también pide atención.
    private var hayAlgoAhora: Bool {
        !descargasActivas.isEmpty || !alertasVivas.isEmpty || avisoActual != nil
    }

    /// Texto del aviso de transferencia: nombra la acción intentada y conserva
    /// el motivo real del backend. Sin esto, Pausar o Reanudar podían fallar
    /// sin dejar rastro en Inicio.
    nonisolated static func avisoTransferencia(_ aviso: String?) -> (texto: String, esError: Bool)? {
        guard let aviso else { return nil }
        return (TextosZona02d.t("inicio.no-se-pudo-cambiar-la-descarga", "\(aviso)"), true)
    }

    /// Aviso de una cola que no se pudo leer. Con descargas activas la fila ya
    /// muestra su estado: no se tapa con un error de relectura.
    nonisolated static func avisoCola(_ fase: FaseCola?,
                                      hayDescargasActivas: Bool) -> (texto: String, esError: Bool)? {
        guard !hayDescargasActivas, case .error(let motivo)? = fase else { return nil }
        return (TextosZona02d.t("inicio.no-se-pudo-leer-la-cola", "\(motivo)"), true)
    }

    /// Motivo visible de la última acción fallida en «Ahora».
    private var avisoActual: (texto: String, esError: Bool)? {
        if let transferencia = Self.avisoTransferencia(descargas?.avisoTransferencia) {
            return transferencia
        }
        return Self.avisoCola(descargas?.faseCola,
                              hayDescargasActivas: !descargasActivas.isEmpty)
    }

    private func filaDescarga(_ descarga: Descarga) -> some View {
        let progreso = PresentacionDescargas.progreso(descarga)
        let pausada = descarga.estado == "pausada"
        return HStack(spacing: Estilo.espacioControl) {
            // El texto de la fila se lee como una unidad; el botón queda fuera
            // del grupo para no perderse al combinar los hijos (accesible y
            // pulsable por separado).
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.descargas)
                    .foregroundStyle(Estilo.textoSecundario)
                    .accessibilityHidden(true)
                Text(PresentacionDescargas.titulo(descarga))
                    .font(Estilo.mono(12))
                    .foregroundStyle(Estilo.texto)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Estilo.espacioControl)
                if descarga.estado != "descargando" {
                    Text(progreso.etiqueta).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize()
                }
                if let fraccion = progreso.fraccion {
                    BarraCapacidad(fraccion: fraccion, tinte: pausada ? Estilo.iconoTerciario : Estilo.acento, altura: 4)
                        .frame(width: 96)
                    Text(TextosZona02d.t("inicio.texto", "\(Int((fraccion * 100).rounded()))"))
                        .font(Estilo.mono(12))
                        .foregroundStyle(Estilo.textoEnfasis)
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(TextosZona02d.t("inicio.texto-2", "\(PresentacionDescargas.titulo(descarga))", "\(progreso.etiqueta)"))
            Button(pausada ? TextosZona02d.t("estudio.recuperacion.reanudar") : TextosZona02d.t("estudio.video.pausar")) {
                Task { await descargas?.pausarOReanudar(descarga) }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(descargas == nil)
            .tooltipBrida(descargas == nil
                          ? TextosZona02d.t("inicio.la-cola-de-descargas-no-esta")
                          : (pausada ? TextosZona02d.t("inicio.reanuda-esta-descarga-donde-se-quedo")
                                     : TextosZona02d.t("inicio.pausa-esta-descarga-y-conserva-lo")))
        }
    }

    private func filaAviso(_ texto: String, esError: Bool, fecha: String? = nil, destino: DestinoAviso? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(esError ? .error : .aviso)
                .foregroundStyle(esError ? Estilo.estadoError : Estilo.estadoTrabajando)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(texto)
                    .font(Estilo.descripcion)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                if let fecha {
                    Text(fecha)
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                }
                if let destino {
                    Button(destino.titulo) { resolver(destino) }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel("\(destino.titulo): \(texto)")
                        .padding(.top, Estilo.espacioMicro)
                }
            }
        }
    }

    private func releer() {
        guard let almacen else { return }
        Task {
            await almacen.cargarInicio()
            await almacen.cargarCapacidad()
            await descargas?.cargarCola()
            await cargarRecientes()
        }
    }

    // MARK: - Retomar: última conversación y última creación

    private var retomar: some View {
        PanelBrida(titulo: TextosZona02d.t("inicio.retomar")) {
            VStack(alignment: .leading, spacing: 0) {
                if let chat = recientes.chat {
                    filaReciente(chat, icono: .asistente, etiqueta: TextosZona02d.t("inicio.ultimo-chat"),
                                 entidad: IdFichaUniversal(tipo: .chat, referencia: chat.id, titulo: chat.titulo))
                }
                if recientes.chat != nil, recientes.generacion != nil { ReglaBrida() }
                if let generacion = recientes.generacion {
                    filaReciente(generacion, icono: .galeriaGeneraciones, etiqueta: TextosZona02d.t("inicio.ultima-generacion"),
                                 entidad: IdFichaUniversal(tipo: .generacion, referencia: generacion.id, titulo: generacion.titulo,
                                                           pestanaGaleria: PestanaGaleria.imagen.rawValue))
                }
            }
        }
    }

    /// La fila entera abre lo que nombra: una conversación, en el chat; una creación, en su ficha.
    private func filaReciente(_ reciente: RecientesInicio.Referencia, icono: IconoBrida, etiqueta: String,
                              entidad: IdFichaUniversal) -> some View {
        Button {
            if entidad.tipo == .chat, let id = UUID(uuidString: reciente.id) {
                AperturaChatBrida.abrir(id: id)
                estado?.abrirAsistente(.vision)
            } else {
                estado?.solicitarFicha(entidad)
                openWindow(id: VentanaFichaUniversalScene.id, value: entidad)
            }
        } label: {
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                Group {
                    if let imagen = reciente.imagen {
                        MiniaturaRutaGaleria(url: imagen, lado: 120).marcoBrida(pieza: .control)
                    } else {
                        IconoPixel(icono).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(reciente.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.tail)
                    Text(TextosZona02d.t("comun.formato-dos-partes", etiqueta, reciente.cuando))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Estilo.espacioControl)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .accessibilityElement(children: .combine)
    }

    /// Lee generaciones y conversaciones guardadas: solo datos reales del
    /// equipo. El recorrido de la galería va fuera del hilo principal; el
    /// historial de chats es local y pequeño.
    private func cargarRecientes() async {
        let generaciones = await Task.detached(priority: .utility) {
            GaleriaGeneraciones.leer()
        }.value
        let conversaciones = (try? DirectorioConversacionesVLM().cargar()) ?? []
        recientes = RecientesInicio(generaciones: generaciones, conversaciones: conversaciones)
        estado?.memoria.recientes = recientes
    }

    // MARK: - Modelos

    private static let modelosALaVista = 5

    /// Los demás. Primero, los que están encendidos.
    private var modelosVisibles: [FilaModelo] {
        let arriba = encendidos.first?.id ?? datos.destacado?.id
        let otros = datos.filas.filter { $0.id != arriba }
        return otros.filter(\.estado.estaCargado) + otros.filter { !$0.estado.estaCargado }
    }

    /// Qué más hay en este Mac y para qué sirve cada uno. Un clic abre su ficha.
    private var listaModelos: some View {
        PanelBrida(titulo: TextosZona02d.t("inicio.modelos")) {
            Button(TextosZona02d.t("inicio.ver-inventario")) { ir(a: "inventario") }.buttonStyle(.bridaSecundario)
        } contenido: {
            PorPiezas(espacio: 0) {
                ForEach(Array(modelosVisibles.prefix(Self.modelosALaVista).enumerated()), id: \.element.id) { indice, fila in
                    VStack(alignment: .leading, spacing: 0) {
                        if indice > 0 { ReglaBrida() }
                        filaModelo(fila)
                    }
                }
            }
        }
    }

    private func filaModelo(_ fila: FilaModelo) -> some View {
        Button { abrirFicha(fila) } label: {
            HStack(spacing: Estilo.espacioGrupo) {
                IconoModelo(id: fila.modelo.id, tamano: 28, nombre: fila.modelo.nombre)
                VStack(alignment: .leading, spacing: 2) {
                    Text(nombre(fila)).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1)
                    Text(ParaQueSirve.frase(fila))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                }
                Spacer(minLength: Estilo.espacioControl)
                // Apagado es lo normal: solo se señala lo contrario.
                if fila.estado.estaCargado || almacen?.estadoDeCarga(fila.modelo) != .parado { ChipEstadoModelo(fila: fila) }
            }
            .padding(.vertical, Estilo.espacioControl)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .disabled(gestorFichas == nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint(TextosZona02d.t("inicio.abre-la-ficha-completa-del-modelo"))
    }

    // MARK: - Capacidad

    private var capacidad: some View {
        PanelBrida(titulo: TextosZona02d.t("capacidad.capacidad")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if let enMarcha = datos.enMarcha {
                    FilaClaveValor(TextosZona02d.t("datos.modelos"),
                                   ResumenEnMarchaVista.linea(enMarcha, paraModelosGib: almacen?.capacidad.valor?.memoria.paraModelosGib),
                                   anchoClave: 88)
                }
                if presion == .normal { botonLiberar }
                // Sin `almacenamientos.json`, el medidor de siempre. Con él, solo lo conectado.
                if !datos.hayInventario, datos.avisoAlmacenamiento == nil {
                    medidor(
                        etiqueta: datos.nombreDisco ?? nombreTroncal.titulo,
                        valor: disco.valor,
                        detalle: disco.detalle,
                        fraccion: datos.fraccionDiscoOcupada,
                        chip: chipDisco
                    )
                }
                ForEach(datos.almacenamientos) { almacenamiento in
                    medidor(
                        etiqueta: almacenamiento.nombreVisible(troncal: nombreTroncal),
                        valor: FormatoNumeros.bytes(almacenamiento.libreBytes),
                        detalle: Self.detalleAlmacenamiento(almacenamiento),
                        fraccion: almacenamiento.fraccionOcupada,
                        chip: (TextosZona02d.t("inicio.conectado"), .activo)
                    )
                }
                if let aviso = datos.avisoAlmacenamiento {
                    Text(aviso)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
                EtiquetaTermica()
                ReglaBrida()
                PanelCapacidad(modo: .inicio)
                ReglaBrida()
                FilaClaveValor(TextosZona02d.t("inicio.servicios"), textoServicios, anchoClave: 88)
                FilaClaveValor(TextosZona02d.t("inicio.avisos"), datos.textoAvisos, anchoClave: 88)
                if let servicios = datos.marcaServicios {
                    frescura(TextosZona02d.t("inicio.servicios"), servicios)
                }
                if let disco = datos.marcaDisco {
                    frescura(TextosZona02d.t("inicio.disco"), disco)
                }
                frescura(TextosZona02d.t("comun.memoria"), datos.marcaMemoria)
                ReglaBrida()
                GraficoMemoria(puntos: datos.puntosMemoria)
                ReglaBrida()
                GraficoRendimiento(puntos: datos.puntosRendimiento)
            }
        }
        .destinoDesplazamiento("capacidad-h39")
    }

    private var disco: (valor: String, detalle: String, obsoleto: Bool) {
        let presentacion = DatosPanel.presentacionDisco(
            discoLibre: datos.discoLibre, discoTotal: datos.discoTotal, marca: datos.marcaDisco,
            desmontado: almacen?.estadoCondiciones.activas.contains(.almacenamientoDesmontado) == true)
        return (presentacion.valor, presentacion.detalle, presentacion.obsoleto)
    }

    private var nombreTroncal: NombreAlmacenamiento {
        almacen?.nombreAlmacenamiento ?? NombreAlmacenamiento.actual
    }

    /// «libres de 1,8 TiB · 87 % ocupado · red · 192.0.2.2 · principal»: tipo y papel sin repetir el nombre.
    nonisolated static func detalleAlmacenamiento(_ almacenamiento: AlmacenamientoConectado) -> String {
        var partes = [TextosZona02d.t("inicio.libres-de", "\(FormatoNumeros.bytes(almacenamiento.totalBytes))"),
                      TextosZona02d.t("inicio.ocupado", FormatoNumeros.porcentaje(almacenamiento.fraccionOcupada, decimales: 0...0)),
                      almacenamiento.tipoLegible]
        if let papeles = almacenamiento.papelesTexto { partes.append(papeles) }
        return partes.joined(separator: " · ")
    }

    private var chipDisco: (texto: String, tono: InsigniaBrida.Tono) {
        if almacen?.estadoCondiciones.activas.contains(.almacenamientoDesmontado) == true {
            return (TextosZona02d.t("inicio.desconectado"), .aviso)
        }
        if disco.obsoleto { return (TextosZona02d.t("inicio.sin-lectura"), .aviso) }
        return (TextosZona02d.t("inicio.conectado"), .activo)
    }

    private var textoServicios: String {
        guard datos.serviciosTotales > 0 else { return TextosZona02d.t("inicio.sin-lectura") }
        let fallos = datos.serviciosConFallos == 0
            ? TextosZona02d.t("inicio.sin-fallos")
            : TextosZona02d.t("inicio.con-fallos", "\(FormatoNumeros.entero(datos.serviciosConFallos))")
        return TextosZona02d.t("inicio.vigilados", "\(FormatoNumeros.entero(datos.serviciosTotales))", "\(fallos)")
    }

    private func frescura(_ nombre: String, _ marca: MarcaFrescura) -> some View {
        Text(marca.etiqueta(nombre))
            .font(Estilo.procedencia)
            .foregroundStyle(Estilo.textoSecundario)
            .tooltipBrida(marca.fuente)
    }

    private func medidor(
        etiqueta: String, valor: String, detalle: String, fraccion: Double,
        chip: (texto: String, tono: InsigniaBrida.Tono)
    ) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(etiqueta)
                Spacer(minLength: Estilo.espacioControl)
                InsigniaBrida(chip.texto, tono: chip.tono)
            }
            // El detalle se ajusta a la anchura: pasa a otra línea en vez de cortarse.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    valorMedidor(valor)
                    detalleMedidor(detalle).fixedSize()
                }
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    valorMedidor(valor)
                    detalleMedidor(detalle).fixedSize(horizontal: false, vertical: true)
                }
            }
            BarraCapacidad(fraccion: fraccion, tinte: Estilo.acento, altura: 4)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02d.t("inicio.texto-3", "\(etiqueta)", "\(valor)", "\(detalle)", "\(chip.texto)"))
    }

    private func valorMedidor(_ valor: String) -> some View {
        Text(valor)
            .font(Estilo.tituloVista)
            .foregroundStyle(Estilo.texto)
            .monospacedDigit()
            .cifraViva(valor)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func detalleMedidor(_ detalle: String) -> some View {
        Text(detalle)
            .font(Estilo.descripcion)
            .foregroundStyle(Estilo.textoSecundario)
    }
}

/// Una frase y un botón a lo ancho: lo que Inicio dice cuando no hay un modelo que enseñar.
struct EnunciadoInicio<Accion: View>: View {
    let titulo: String
    let frase: String
    @ViewBuilder let accion: Accion

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
                Text(frase).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            accion
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cajaBrida()
    }
}

/// Lo reciente para retomar desde Inicio: la última generación guardada y la
/// última conversación, con lo mínimo para reconocerlas. Puro: recibe las
/// listas leídas y decide; sin datos no inventa filas.
nonisolated struct RecientesInicio: Equatable, Sendable {
    struct Referencia: Equatable, Sendable {
        /// Identificador con el que se abre la ficha (job de la generación o
        /// UUID de la conversación), nunca para mostrar.
        let id: String
        let titulo: String
        /// Cuándo, ya legible.
        let cuando: String
        /// Lo creado, si se puede enseñar en pequeño.
        var imagen: URL?
    }

    var generacion: Referencia?
    var chat: Referencia?

    var vacio: Bool { generacion == nil && chat == nil }

    init(generacion: Referencia? = nil, chat: Referencia? = nil) {
        self.generacion = generacion
        self.chat = chat
    }

    init(generaciones: [EntradaGaleria], conversaciones: [ConversacionVLM]) {
        if let ultima = generaciones.max(by: {
            ($0.receta.terminada ?? "") < ($1.receta.terminada ?? "")
        }) {
            let id = ultima.receta.modelo?.id ?? ""
            let modelo = NombreModelo.visible(id).nombre
            let titulo = modelo.isEmpty ? TextosZona02d.t("inicio.generacion-de-imagen") : modelo
            generacion = Referencia(
                id: ultima.id,
                titulo: titulo,
                cuando: ultima.fechaTexto,
                imagen: ultima.imagen)
        }
        if let ultimo = conversaciones.max(by: { $0.actualizada < $1.actualizada }) {
            chat = Referencia(
                id: ultimo.id.uuidString,
                titulo: ultimo.titulo,
                cuando: Self.fecha(ultimo.actualizada))
        }
    }

    /// Fecha corta y estable para la línea de la fila («01/12/26 13:24»).
    nonisolated static func fecha(_ fecha: Date) -> String {
        FormatoNumeros.fecha(fecha)
    }
}

/// El icono, los textos y las acciones del modelo listo: en fila si caben y apilados si no.
private struct AcomodoProtagonista<Icono: View, Textos: View, Acciones: View>: View {
    let estrecho: Bool
    @ViewBuilder let icono: Icono
    @ViewBuilder let textos: Textos
    @ViewBuilder let acciones: Acciones

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
                icono
                VStack(alignment: .leading, spacing: Estilo.espacioControl) { textos }
                Spacer(minLength: 0)
            }
            if estrecho {
                FlujoBrida(espacio: Estilo.espacioControl) { acciones }
            } else {
                HStack(spacing: Estilo.espacioControl) { acciones }
            }
        }
        .padding(.vertical, Estilo.espacioControl)
    }
}
