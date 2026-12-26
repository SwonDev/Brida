//
//  VistaAlmacenamiento.swift — cuánto sitio queda, qué lo ocupa y qué se puede liberar
//
//  Tres preguntas, en ese orden. Rutas, carpetas, versiones y quién usa cada archivo van plegados en «Más detalles».
//  El desglose llega de una orden de solo lectura; liberar es cosa de `VistaLimpieza`, con su confirmación.
//

import GestorModelosCore
import SwiftUI

/// Fechas del desglose (locale es_ES).
enum FormatoAlmacenamiento {
    static func fecha(_ texto: String?) -> String {
        guard let texto, let fecha = FormatoNumeros.parsearFecha(texto) else { return TextosZona02d.t("comun.sin-fecha") }
        return FormatoNumeros.fecha(fecha)
    }
}

struct VistaAlmacenamiento: View {
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(AlmacenApp.self) private var almacen
    @State private var limpieza: AlmacenLimpieza
    @State private var espacio: AlmacenEspacio
    /// Lo que se pidió vaciar desde las conversaciones: lo prepara la lista de «Optimizar espacio».
    @State private var rutaPorQuitar: String?
    @State var mostrarVacias = false
    @State var ancho: CGFloat = 1000
    /// Bloque elegido en el mapa: enseña debajo lo que hay en él.
    @State private var bloqueMapa: BloqueMapa?
    /// La modalidad la declara `modelos-servicios` para los modelos que usan
    /// cada carpeta.
    @State private var servicios: AlmacenServicios
    @State private var filtroModalidad: ModalidadBrida?
    /// Barra de filtros plegada, recordada entre sesiones.
    @AppStorage("b4.almacenamiento.filtros.plegada") private var barraPlegada = false
    /// «Más detalles» abierto: lo sigue estando al volver a la sección.
    @AppStorage("b4.almacenamiento.detalle") private var conDetalle = false

    init(cliente: BackendCliente = BackendCliente(), firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida) {
        _limpieza = State(initialValue: AlmacenLimpieza(cliente: cliente, firmador: firmador))
        _espacio = State(initialValue: AlmacenEspacio(cliente: cliente))
        _servicios = State(initialValue: AlmacenServicios())
    }

    /// La sección: con lo que leyó la última vez que se vio.
    init(memoria: MemoriaSecciones) {
        _limpieza = State(initialValue: memoria.limpieza)
        _espacio = State(initialValue: memoria.espacio)
        _servicios = State(initialValue: memoria.servicios)
    }

    private var entradas: [EntradaMapa] {
        guard let valor = almacen.almacenamiento.valor, visibilidad(valor).seMuestra else { return [] }
        return PresentacionMapa.entradas(valor, modalidades: modalidadesInstaladas) { ModalidadBrida.desdeClave($0)?.titulo }
    }

    /// Lo que el Inventario ya sabe de cada modelo, por su identificador y su repositorio.
    private var modalidadesInstaladas: [String: String] {
        var salida: [String: String] = [:]
        for fila in almacen.inventario.valor ?? [] {
            guard let modalidad = fila.modalidades.first.flatMap(ModalidadBrida.desdeClave) else { continue }
            for clave in [fila.id, fila.repo].compactMap({ $0?.lowercased() }) { salida[clave] = modalidad.titulo }
        }
        return salida
    }

    /// La primera lectura del disco tarda: hasta que llega, un vacío no quiere decir que no haya nada.
    private var midiendo: Bool { almacen.midiendoAlmacenamiento }

    private func filtrar(_ listado: [EntradaMapa]) -> [EntradaMapa] {
        listado.filter {
            ModalidadBrida.coincide(
                claves: ModalidadesDeclaradas.claves(entrada: $0, servicios: servicios.servicios),
                con: filtroModalidad)
        }
    }

    /// La condición global manda sobre el dato del backend: si la banda dice
    /// que el volumen no está montado, la ficha no puede presentarlo como vivo.
    static func estaDesmontado(montado: Bool, condicionGlobal: Bool) -> Bool {
        condicionGlobal || !montado
    }

    static func notaVolumen(montado: Bool, condicionGlobal: Bool) -> String? {
        guard estaDesmontado(montado: montado, condicionGlobal: condicionGlobal) else { return nil }
        return TextosZona02d.t("almacenamiento.volumen-no-conectado")
    }

    var body: some View {
        let entradasActuales = entradas
        let filtradas = filtrar(entradasActuales)
        let recuentos = ModalidadBrida.recuentos(entradasActuales.map {
            ModalidadesDeclaradas.claves(entrada: $0, servicios: servicios.servicios)
        })
        ContenedorSeccion {
            PorPiezas(espacio: Estilo.espacioTarjeta) {
                if let motivo = almacen.almacenamiento.errorInstantanea {
                    AvisoInstantanea(motivo: motivo, hora: almacen.almacenamiento.horaInstantanea) {
                        Task { await almacen.cargarAlmacenamiento() }
                    }
                }
                contenido(entradas: entradasActuales, filtradas: filtradas, recuentos: recuentos)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        }
        .cabeceraBrida(
            subtitulo: almacen.nombreAlmacenamiento.nombreTroncal.map { TextosZona02d.t("almacenamiento.subtitulo-disco", $0) }
                ?? TextosZona02d.t("almacenamiento.subtitulo"),
            lectura: almacen.estadoCondiciones.activas.contains(.almacenamientoDesmontado)
                ? TextosZona02d.t("almacenamiento.ultima-lectura")
                : nil,
            marca: almacen.estadoCondiciones.activas.contains(.almacenamientoDesmontado) ? nil : almacen.almacenamiento.marca,
            indicador: IndicadorCabecera.desde(almacen.almacenamiento)
        )
        .environment(limpieza)
        .onChange(of: almacen.almacenamientos) { limpieza.invalidarPorCambioDeAlmacenamiento() }
        .task { await almacen.cargarSiHaceFalta(.inventario) }
        .task {
            limpieza.volumenPermiteLimpieza = { [almacen] in Self.limpiezaPermitida(almacen) }
            async let disco: Void = LecturaAlEntrar.almacenamiento(almacen, espacio: espacio)
            async let motores: Void = LecturaAlEntrar.servicios(servicios, almacen)
            _ = await (disco, motores)
        }
    }

    private func releerTrasLiberar() async {
        async let conversaciones: Void = espacio.cargar()
        async let disco: Void = almacen.cargarAlmacenamiento()
        async let motores: Void = almacen.cargarCatalogoMotores()
        _ = await (conversaciones, disco, motores)
        // Va detrás: qué motor le falta a cada modelo sale del catálogo recién leído.
        await almacen.cargarInventario()
    }

    /// No espera al desglose, que tarda: se ofrece en cuanto se sabe.
    @ViewBuilder
    private var liberar: some View {
        if let retenido = espacio.retenido, retenido.avisar { PanelEspacioRetenido(retenido: retenido) }
        // La limpieza solo se ofrece sobre un volumen conectado y verificado.
        if limpiezaPermitida {
            VistaLimpieza(midiendo: midiendo, pedido: $rutaPorQuitar) { Task { await releerTrasLiberar() } }
        }
    }

    @ViewBuilder
    private var conversaciones: some View {
        if limpiezaPermitida { PanelConversaciones(almacen: espacio) { rutaPorQuitar = $0 } }
        if AlmacenTareas.compartido != nil { PanelCopiasTareas { secciones?.abrirTareas() } }
    }

    /// Los demás discos. El principal ya encabeza la sección.
    @ViewBuilder
    private var discos: some View {
        switch almacen.almacenamientos {
        case .lista(let inventario) where inventario.almacenamientos.count < 2: EmptyView()
        default:
            PanelAlmacenamientosConectados(lectura: almacen.almacenamientos, troncal: almacen.nombreAlmacenamiento) {
                Task { await almacen.cargarAlmacenamiento() }
            }
        }
    }

    /// Siempre el mismo orden, llegue lo que llegue: el disco, lo que se puede liberar, el mapa y el resto.
    @ViewBuilder
    private func contenido(entradas: [EntradaMapa], filtradas: [EntradaMapa], recuentos: [ModalidadBrida: Int]) -> some View {
        let desglose = almacen.almacenamiento.valor.flatMap { visibilidad($0).seMuestra ? $0 : nil }
        disco
        liberar
        if let desglose {
            MapaAlmacenamiento(respuesta: desglose, entradas: entradas, midiendo: midiendo, seleccion: $bloqueMapa)
        } else if almacen.almacenamiento.fase == .cargando {
            // Su sitio, para que lo de debajo no baje al llegar.
            PanelBrida(titulo: TextosZona02d.t("almacenamiento.mapa-titulo")) {
                EstadoCargando(seccion: TextosZona02d.t("almacenamiento.midiendo"), forma: .lineas)
                    .frame(minHeight: MapaAlmacenamiento.altoReservado, alignment: .top)
            }
        }
        conversaciones
        discos
        if let desglose { masDetalles(desglose, entradas: entradas, filtradas: filtradas, recuentos: recuentos) }
    }

    @ViewBuilder
    private var disco: some View {
        switch almacen.almacenamiento.fase {
        case .cargando:
            EstadoCargando(seccion: TextosZona02d.t("almacenamiento.cargando-espacio", "\(almacen.nombreAlmacenamiento.de)"), forma: .almacenamiento)
        case .error(let motivo):
            EstadoSinDatos(
                titulo: TextosZona02d.t("almacenamiento.sin-desglose", "\(almacen.nombreAlmacenamiento.de)"),
                causa: motivo,
                esError: true,
                detalle: almacen.almacenamiento.detalle
            ) { Task { await almacen.cargarAlmacenamiento() } }
        case .vacio:
            EstadoSinDatos(
                titulo: TextosZona02d.t("almacenamiento.sin-elegir"),
                causa: TextosZona02d.t("almacenamiento.sin-elegir-causa"),
                esError: false
            ) { Task { await almacen.cargarAlmacenamiento() } }
        case .listo, .obsoleto:
            if let respuesta = almacen.almacenamiento.valor {
                switch visibilidad(respuesta) {
                case .mostrar(let nombre):
                    bloqueAlmacenamiento(respuesta, nombre: nombre ?? almacen.nombreAlmacenamiento.titulo)
                case .sinVerificar(let nombre):
                    Text(TextosZona02d.t("almacenamiento.volumen-no-verificado", "\(nombre)"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                    bloqueAlmacenamiento(respuesta, nombre: nombre)
                case .desconectado(let aviso):
                    EstadoSinDatos(titulo: TextosZona02d.t("almacenamiento.sin-inventario"), causa: aviso, esError: false,
                                   accion: TextosZona02d.t("ux.volver-a-leer")) { Task { await almacen.cargarAlmacenamiento() } }
                }
            }
        }
    }

    /// Lo guardado de un volumen que no figura entre los conectados no se dibuja.
    private func visibilidad(_ respuesta: RespuestaAlmacenamiento) -> VisibilidadDatosVolumen {
        Self.visibilidad(respuesta, almacen: almacen)
    }

    static func visibilidad(_ respuesta: RespuestaAlmacenamiento, almacen: AlmacenApp) -> VisibilidadDatosVolumen {
        VisibilidadDatosVolumen.decidir(
            rutaVolumen: respuesta.volumen?.ruta,
            inventario: almacen.almacenamientos.inventario,
            troncal: almacen.nombreAlmacenamiento)
    }

    private var limpiezaPermitida: Bool { Self.limpiezaPermitida(almacen) }

    /// Con desglose, lo decide su volumen; sin él, que el principal esté conectado (sin inventario, como antes).
    static func limpiezaPermitida(_ almacen: AlmacenApp) -> Bool {
        if let respuesta = almacen.almacenamiento.valor {
            return visibilidad(respuesta, almacen: almacen).permiteLimpieza
        }
        guard let inventario = almacen.almacenamientos.inventario else { return true }
        return inventario.almacenamientos.contains {
            $0.esTroncal(de: almacen.nombreAlmacenamiento) && !$0.sinVerificar
        }
    }

    private func masDetalles(
        _ respuesta: RespuestaAlmacenamiento, entradas: [EntradaMapa], filtradas: [EntradaMapa], recuentos: [ModalidadBrida: Int]
    ) -> some View {
        DesplegableBrida(ContratoUX.masDetalles, recordado: $conDetalle, sangria: 0, tituloAbierto: ContratoUX.menosDetalles) {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if !entradas.isEmpty {
                    BarraModalidadSeccion(
                        seccion: almacen.nombreAlmacenamiento.titulo, recuentos: recuentos,
                        filtradas: filtradas.count, total: entradas.count,
                        singular: TextosZona02d.t("almacenamiento.entrada-uno"), plural: TextosZona02d.t("almacenamiento.entrada-otros"),
                        seleccion: $filtroModalidad, plegada: $barraPlegada)
                }
                detalle(respuesta, ids: Set(filtradas.map(\.id)))
                rutas(respuesta)
                if let limites = respuesta.limites { notaLimites(limites) }
            }
        }
    }

    @ViewBuilder
    private func detalle(_ respuesta: RespuestaAlmacenamiento, ids: Set<String>) -> some View {
        if ancho / Estilo.escalaLetra >= 1240 {
            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    columnaIzquierda(respuesta, ids: ids)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    columnaDerecha(respuesta, ids: ids)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            columnaIzquierda(respuesta, ids: ids)
            columnaDerecha(respuesta, ids: ids)
        }
    }

    @ViewBuilder
    private func columnaIzquierda(_ respuesta: RespuestaAlmacenamiento, ids: Set<String>) -> some View {
        let carpetas = respuesta.carpetas.filter { ids.contains(PresentacionMapa.id($0.ruta, origen: "carpetas")) }
        // Los que ya están en su propia lista se ven allí, sin nadie que los use.
        let huerfanos = respuesta.huerfanos.filter { ids.contains(PresentacionMapa.id($0.ruta, origen: "huerfanos")) }
        if !carpetas.isEmpty {
            bloqueCarpetas(carpetas)
        }
        if !huerfanos.isEmpty {
            bloqueHuerfanos(huerfanos)
        }
    }

    @ViewBuilder
    private func columnaDerecha(_ respuesta: RespuestaAlmacenamiento, ids: Set<String>) -> some View {
        let repos = respuesta.huggingface.filter { ids.contains(PresentacionMapa.id($0.ruta, origen: "huggingface")) }
        let modelos = respuesta.modelos.filter { ids.contains(PresentacionMapa.id($0.ruta, origen: "modelos")) }
        let packs = respuesta.packs.filter { ids.contains(PresentacionMapa.id($0.ruta, origen: "packs")) }
        let ollama = respuesta.ollama.filter { ids.contains(PresentacionMapa.id($0.ruta, origen: "ollama")) }
        if !repos.isEmpty {
            bloqueReposHF(repos)
        }
        if !modelos.isEmpty || !packs.isEmpty || !ollama.isEmpty {
            bloquePesos(modelos: modelos, packs: packs, ollama: ollama)
        }
    }

    /// Dónde está el disco y con qué formato: solo hace falta para buscarlo a mano.
    @ViewBuilder
    private func rutas(_ respuesta: RespuestaAlmacenamiento) -> some View {
        let carpeta = respuesta.raiz?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        PanelBrida(titulo: TextosZona02d.t("almacenamiento.donde")) {
            if !carpeta.isEmpty { FilaClaveValor(TextosZona02d.t("almacenamiento.carpeta-brida"), carpeta.abreviandoCarpetaPersonal) }
            if let volumen = respuesta.volumen {
                FilaClaveValor(TextosZona02d.t("almacenamiento.volumen"), volumen.ruta.abreviandoCarpetaPersonal)
                FilaClaveValor(TextosZona02d.t("almacenamiento.formato"), volumen.sistema.uppercased())
            }
        }
    }

    @ViewBuilder
    private func bloqueAlmacenamiento(_ respuesta: RespuestaAlmacenamiento, nombre: String) -> some View {
        if let volumen = respuesta.volumen {
            bloqueVolumen(volumen, nombre: nombre)
        } else {
            PanelBrida(titulo: nombre) {
                Text(TextosZona02d.t("almacenamiento.sin-cifras-volumen"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Lo primero que se busca: cuánto sitio queda.
    private func bloqueVolumen(_ volumen: VolumenAlmacenamiento, nombre: String) -> some View {
        let condicion = almacen.estadoCondiciones.activas.contains(.almacenamientoDesmontado)
        let espacio = volumen.espacio
        let desmontado = Self.estaDesmontado(montado: volumen.montado, condicionGlobal: condicion)
        return PanelBrida(titulo: nombre) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(FormatoNumeros.bytes(espacio.libreBytes))
                    .font(Estilo.mono(28)).foregroundStyle(Estilo.texto).monospacedDigit()
                Text(TextosZona02d.t("almacenamiento.libres-de", FormatoNumeros.bytes(espacio.totalBytes)))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).monospacedDigit()
                Spacer(minLength: 0)
                // Que esté conectado es lo normal: solo se dice lo contrario.
                if desmontado { InsigniaBrida(TextosZona02d.t("almacenamiento.no-conectado"), tono: .error) }
            }
            .accessibilityElement(children: .combine)
            BarraCapacidad(fraccion: espacio.fraccionOcupada,
                           tinte: desmontado ? Estilo.lineaFuerte : Estilo.acento, altura: 6,
                           etiquetaAccesible: TextosZona02d.t("almacenamiento.espacio-libre-volumen"))
            if !desmontado { NotaEspacioPurgable(ruta: volumen.ruta) }
            if let nota = Self.notaVolumen(montado: volumen.montado, condicionGlobal: condicion) {
                Text(nota)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
