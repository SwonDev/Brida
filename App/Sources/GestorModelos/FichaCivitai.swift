//
//  FichaCivitai.swift — vista grande del modelo de Civitai
//
//  Se superpone a los resultados (que siguen vivos debajo y conservan su
//  desplazamiento). A la izquierda, las muestras en grande; a la derecha, la
//  receta de la muestra elegida, versiones y archivos, palabras entrenadas,
//  estadísticas, creador, licencia y el plan. Por debajo de 1000 pt, una sola
//  columna. Esc o «Resultados» vuelve.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

/// Estado observable aislado del índice de muestra activa en la ficha.
/// Al vivir fuera del cuerpo raíz de `FichaCivitai`, cambiar de muestra con el
/// teclado o la tira solo invalida el visor y la receta, sin recalcular versiones,
/// plan ni descripción Markdown del modelo.
@Observable
final class EstadoMuestraCivitai {
    var indice = 0

    @discardableResult
    func mover(_ paso: Int, total: Int) -> Bool {
        guard total > 1 else { return false }
        indice = ((indice + paso) % total + total) % total
        return true
    }

    func ajustar(total: Int) {
        if indice >= total { indice = 0 }
    }

    func reiniciar() {
        indice = 0
    }
}

struct FichaCivitai: View {
    let cerrar: () -> Void
    var posicionExterna: Binding<ScrollPosition>? = nil
    @Environment(AlmacenExplorador.self) private var almacen
    @Environment(AlmacenDescargas.self) private var descargas
    /// Ancho real del panel. Empieza en 0 (disposición estrecha) y se mide al
    /// montar: el inspector nunca supera 360 pt, así que la cabecera se apila.
    @State private var ancho: CGFloat = 0
    @State private var estadoMuestra = EstadoMuestraCivitai()
    @State private var versionElegida: String?
    @State private var archivoElegido: String?
    @FocusState private var foco: Bool
    @State private var posicionInterna = ScrollPosition()
    @State private var planAConfirmar: PlanEnCola?

    private var posicion: Binding<ScrollPosition> { posicionExterna ?? $posicionInterna }

    private var item: ItemCatalogo? { almacen.ficha.item }
    @State private var preferencias = PreferenciasCivitai.compartidas

    private func version(de item: ItemCatalogo?) -> VersionCivitai? {
        guard let item else { return nil }
        return item.versionesCivitai.first { $0.id == versionElegida } ?? item.versionActual
    }

    private func archivo(de version: VersionCivitai?) -> ArchivoVersionCivitai? {
        version?.archivos.first { $0.id == archivoElegido } ?? version?.archivoPrincipal
    }

    var body: some View {
        let itemActual = item
        let versionActual = version(de: itemActual)
        let archivoActual = archivo(de: versionActual)
        let muestrasActuales = itemActual?.muestras(
            versionId: versionActual?.id,
            adultos: preferencias.contenidoAdultos
        ) ?? []

        VStack(alignment: .leading, spacing: 0) {
            if let itemActual { CabeceraFichaCivitai(item: itemActual, ancho: ancho, cerrar: cerrar) }
            ReglaBrida()
            contenido(item: itemActual, version: versionActual, archivo: archivoActual, muestras: muestrasActuales)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        .onAppear {
            foco = true
            if ArgumentosCaptura.fixtureR1() == "civitai" {
                preferencias.contenidoAdultos = true
            }
        }
        .onChange(of: itemActual?.id, initial: true) { _, _ in
            estadoMuestra.reiniciar()
            versionElegida = itemActual?.versionActual?.id
            archivoElegido = nil
        }
        .onChange(of: muestrasActuales.count) { _, total in
            estadoMuestra.ajustar(total: total)
        }
        .fichaALaVista(itemActual.map {
            IdFichaModelo(origen: .civitai, id: IdFichaModelo.clave($0.id), referencia: $0.id, titulo: $0.nombre)
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("civitai.ficha.etiqueta", itemActual?.nombre ?? TextosZona02a.t("civitai.modelo.generico")))
        .hojaBrida(item: $planAConfirmar, titulo: TextosZona02a.t("civitai.hoja.confirmar-descarga")) { plan in
            ConfirmacionPlanVista(plan: plan)
        }
    }

    @ViewBuilder
    private func contenido(
        item: ItemCatalogo?,
        version: VersionCivitai?,
        archivo: ArchivoVersionCivitai?,
        muestras: [MuestraGaleria]
    ) -> some View {
        if DisposicionFichaCivitai.columnasIndependientes(ancho: ancho) {
            if DisposicionFichaCivitai.tresColumnas(ancho: ancho) {
                HStack(alignment: .top, spacing: 0) {
                    columnaDesplazable {
                        visor(muestras: muestras, nombre: item?.nombre ?? "modelo")
                            .padding(Estilo.espacioMargen)
                    }
                    ReglaBrida(vertical: true)
                    columnaDesplazable {
                        columnaReceta(item: item, version: version, muestras: muestras)
                            .padding(.horizontal, Estilo.espacioTarjeta)
                            .padding(.vertical, Estilo.espacioMargen)
                    }
                    .frame(width: DisposicionFichaCivitai.anchoReceta(ancho: ancho) + Estilo.espacioTarjeta * 2)
                    ReglaBrida(vertical: true)
                    columnaDesplazablePrincipal {
                        columnaResto(item: item, version: version, archivo: archivo)
                            .padding(.horizontal, Estilo.espacioTarjeta)
                            .padding(.vertical, Estilo.espacioMargen)
                    }
                    .frame(width: DisposicionFichaCivitai.anchoResto(ancho: ancho) + Estilo.espacioTarjeta * 2)
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    columnaDesplazable {
                        visor(muestras: muestras, nombre: item?.nombre ?? "modelo")
                            .padding(Estilo.espacioMargen)
                    }
                    ReglaBrida(vertical: true)
                    columnaDesplazablePrincipal {
                        columnaDatos(item: item, version: version, archivo: archivo, muestras: muestras)
                            .padding(.horizontal, Estilo.espacioTarjeta)
                            .padding(.vertical, Estilo.espacioMargen)
                    }
                    .frame(width: DisposicionFichaCivitai.anchoDatos(ancho: ancho) + Estilo.espacioTarjeta * 2)
                }
            }
        } else {
            columnaDesplazablePrincipal {
                VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                    visor(muestras: muestras, nombre: item?.nombre ?? "modelo")
                    columnaDatos(item: item, version: version, archivo: archivo, muestras: muestras)
                }
                .padding(Estilo.espacioMargen)
            }
        }
    }

    private func columnaDesplazable<Contenido: View>(@ViewBuilder _ contenido: () -> Contenido) -> some View {
        ScrollView(.vertical) {
            contenido()
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .barrasBrida()
        .scrollEdgeEffectHidden(true, for: .all)
    }

    private func columnaDesplazablePrincipal<Contenido: View>(@ViewBuilder _ contenido: () -> Contenido) -> some View {
        ScrollView(.vertical) {
            contenido()
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .barrasBrida()
        .scrollEdgeEffectHidden(true, for: .all)
        .scrollPosition(posicion)
        .task {
            // Solo capturas: `--desplazarficha=<pt>` baja hasta los bloques inferiores.
            guard ArgumentosCaptura.esCaptura,
                  let y = ArgumentosCaptura.valor("desplazarficha").flatMap(Double.init) else { return }
            try? await Task.sleep(for: .seconds(3))
            posicion.wrappedValue.scrollTo(y: y)
        }
    }

    /// El foco de teclado vive solo en el visor: si estuviera en la raíz, todos
    /// los botones de la ficha heredarían el estado «enfocado».
    private func visor(muestras: [MuestraGaleria], nombre: String) -> some View {
        VisorMuestrasEnFichaCivitai(
            estado: estadoMuestra,
            muestras: muestras,
            nombre: nombre,
            foco: $foco,
            cerrar: cerrar
        )
    }

    @ViewBuilder
    private func columnaDatos(
        item: ItemCatalogo?,
        version: VersionCivitai?,
        archivo: ArchivoVersionCivitai?,
        muestras: [MuestraGaleria]
    ) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            columnaReceta(item: item, version: version, muestras: muestras)
            columnaResto(item: item, version: version, archivo: archivo)
        }
    }

    /// Estado y receta de la muestra: la columna de receta en tres columnas.
    @ViewBuilder
    private func columnaReceta(
        item: ItemCatalogo?,
        version: VersionCivitai?,
        muestras: [MuestraGaleria]
    ) -> some View {
        if item != nil {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                estadoFicha
                RecetaMuestraEnFichaCivitai(
                    estado: estadoMuestra,
                    muestras: muestras,
                    cargando: almacen.ficha.fase == .cargando,
                    recursoVersion: recursoVersionCivitai(item: item, version: version, muestras: muestras)
                )
            }
        }
    }

    private func recursoVersionCivitai(
        item: ItemCatalogo?,
        version: VersionCivitai?,
        muestras: [MuestraGaleria]
    ) -> RecursoRecetaMuestra? {
        guard let item, let version,
              SolicitudesCatalogo.versionCivitaiValida(version.idVersion) != nil,
              !version.galeria.isEmpty,
              let tipoCatalogo = item.tipo?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        let tipo: String
        switch tipoCatalogo {
        case "lora": tipo = "LoRA"
        case "checkpoint", "base model": tipo = "Checkpoint"
        default: return nil
        }
        let muestrasDeVersion = Set(version.galeria.map(\.id))
        guard muestras.contains(where: { muestrasDeVersion.contains($0.id) }) else { return nil }
        let archivo = version.archivoPrincipal
        return RecursoRecetaMuestra(
            nombre: archivo?.nombre ?? item.nombre,
            tipo: tipo,
            peso: nil,
            hash: archivo?.sha256,
            versionId: version.idVersion
        )
    }

    /// Versiones, plan y datos del modelo: en dos columnas va bajo la receta; en tres, su propia columna.
    @ViewBuilder
    private func columnaResto(
        item: ItemCatalogo?,
        version: VersionCivitai?,
        archivo: ArchivoVersionCivitai?
    ) -> some View {
        if let item {
            VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
                VersionesCivitai(item: item, version: version, archivo: archivo,
                                 versionElegida: Binding(get: { version?.id }, set: {
                                     elegirVersion($0)
                                 }),
                                 archivoElegido: Binding(get: { archivo?.id }, set: { archivoElegido = $0 }))
                PlanFichaCivitai(item: item, version: version, archivo: archivo, cerrar: cerrar,
                                 confirmarDescarga: prepararConfirmacionDescarga,
                                 versionElegidaExterna: { id in
                                     elegirVersion(id)
                                     Task { await planificarVersion(id) }
                                 })
                DatosModeloCivitai(item: item)
            }
        }
    }

    private func elegirVersion(_ id: String?) {
        versionElegida = id
        archivoElegido = nil
        estadoMuestra.reiniciar()
        // Cambiar de versión actualiza muestras, archivos y plan sin recargar
        // la página. La galería sale de la versión elegida; la receta se
        // conserva emparejada por id de muestra (`muestras(versionId:)`).
        almacen.plan = EstadoPlanPreparado()
        guard let id else { return }
        // `elegirVersion` se llama desde el enlace del menú: si la versión ya
        // trae galería, no hace falta ninguna lectura. Si le falta la receta,
        // se pide esa versión en segundo plano sin bloquear la ficha.
        Task { await almacen.cargarVersionCivitai(id) }
    }

    /// Prepara el plan de `planificar` de una versión concreta sin descargar:
    /// el archivo lo elige el backend, que también revalida el escaneo.
    private func planificarVersion(_ id: String) async {
        guard let item, let version = item.versionesCivitai.first(where: { $0.id == id }),
              let archivo = version.archivoPrincipal else { return }
        var elegido = item
        elegido.revision = version.idVersion ?? item.revision
        await almacen.planificar(proveedor: .civitai, item: elegido, archivo: archivo.id)
    }

    private func prepararConfirmacionDescarga(_ respuesta: RespuestaPlan) {
        guard let id = respuesta.planId, !id.isEmpty else {
            descargas.errorAccion = TextosZona02a.t("zona02a.fichacivitaiswift.005")
            return
        }
        let entrada = AlmacenDescargas.entrada(desde: respuesta)
        descargas.registrarPlan(respuesta, entrada: entrada,
                                titulo: TituloPlanCatalogo.titulo(
                                    nombre: item?.nombre,
                                    valorEntrada: respuesta.entrada.valor,
                                    origen: respuesta.entrada.origen,
                                    respaldo: TextosZona02a.t("zona02a.fichacivitaiswift.001")))
        descargas.errorAccion = nil
        planAConfirmar = descargas.planes.first { $0.id == id }
    }

    @ViewBuilder
    private var estadoFicha: some View {
        switch almacen.ficha.fase {
        case let .requiereCuenta(mensaje), let .noDisponible(mensaje), let .error(mensaje):
            AvisoFichaCivitai(texto: TextosZona02a.t("zona02a.fichacivitaiswift.006", String(describing: (mensaje))), accion: TextosZona02a.t("zona02a.fichacivitaiswift.002")) {
                guard let item else { return }
                Task { await almacen.abrirFicha(proveedor: .civitai, item: item) }
            }
        case let .limite(segundos):
            AvisoFichaCivitai(texto: segundos.map { TextosZona02a.t("zona02a.fichacivitaiswift.007", String(describing: ($0))) }
                ?? TextosZona02a.t("zona02a.fichacivitaiswift.008"), accion: nil, ejecutar: nil)
        default:
            EmptyView()
        }
    }
}

/// Subvista aislada del visor: observa `estado.indice` sin invalidar las demás columnas.
private struct VisorMuestrasEnFichaCivitai: View {
    @Bindable var estado: EstadoMuestraCivitai
    let muestras: [MuestraGaleria]
    let nombre: String
    var foco: FocusState<Bool>.Binding
    let cerrar: () -> Void

    var body: some View {
        VisorMuestrasCivitai(muestras: muestras, indice: $estado.indice, nombre: nombre)
            .receptorFocoBrida(foco)
            .onKeyPress(.leftArrow) { estado.mover(-1, total: muestras.count) ? .handled : .ignored }
            .onKeyPress(.rightArrow) { estado.mover(1, total: muestras.count) ? .handled : .ignored }
            .onKeyPress(.escape) { cerrar(); return .handled }
    }
}

/// Subvista aislada de la receta: solo se recalcula cuando cambia la muestra elegida o la carga.
private struct RecetaMuestraEnFichaCivitai: View {
    let estado: EstadoMuestraCivitai
    let muestras: [MuestraGaleria]
    let cargando: Bool
    let recursoVersion: RecursoRecetaMuestra?

    var body: some View {
        let indiceSeguro = muestras.isEmpty ? nil : min(estado.indice, muestras.count - 1)
        RecetaCivitai(
            muestra: indiceSeguro.map { muestras[$0] },
            posicion: indiceSeguro.map { ($0 + 1, muestras.count) },
            cargando: cargando,
            recursoCivitai: recursoVersion
        )
    }
}

/// Disposición de la ficha de Civitai a ancho completo: galería y datos en dos
/// columnas cuando caben; la galería ocupa todo el ancho que deja la columna de datos.
enum DisposicionFichaCivitai {
    /// Por debajo de este ancho de contenido, la galería y los datos se apilan.
    static let anchoMinimoDosColumnas: CGFloat = 720

    static func dosColumnas(ancho: CGFloat) -> Bool { ancho >= anchoMinimoDosColumnas }

    /// Con dos o tres columnas, cada columna tiene su propio desplazamiento vertical para
    /// mantener el visor (y la receta a 1920 pt) siempre visibles sin huecos vacíos.
    static func columnasIndependientes(ancho: CGFloat) -> Bool { dosColumnas(ancho: ancho) }

    /// Columna de datos: proporcional al ancho, entre 300 y 440 pt.
    static func anchoDatos(ancho: CGFloat) -> CGFloat { min(440, max(300, ancho * 0.36)) }

    /// Desde 1400 pt de contenido, la receta y el resto ocupan dos columnas propias junto a la galería.
    static let anchoMinimoTresColumnas: CGFloat = 1400
    static func tresColumnas(ancho: CGFloat) -> Bool { ancho >= anchoMinimoTresColumnas }
    static func anchoReceta(ancho: CGFloat) -> CGFloat { min(440, max(340, ancho * 0.28)) }
    static func anchoResto(ancho: CGFloat) -> CGFloat { min(440, max(340, ancho * 0.28)) }
}

/// Disposición de la cabecera de la ficha de Civitai. Se decide con el ancho
/// REAL del panel (unos 300–360 pt en el inspector), no con el de la ventana:
/// así el título nunca queda en una columna de dos letras ni un botón se corta.
enum DisposicionCabeceraCivitai: Equatable {
    /// Panel ancho: volver, título flexible y acciones en una sola línea.
    case enFila
    /// Panel estrecho: acciones en una fila que salta de línea y título debajo,
    /// a todo el ancho. Ningún control se comprime hasta recortarse.
    case apilada

    /// Por debajo de este ancho, volver + título + dos acciones no caben sin
    /// recortar el título; la cabecera pasa a dos bloques.
    static let anchoMinimoEnFila: CGFloat = 660

    /// Función pura: la usa la vista y la prueba la fija sin AppKit.
    static func para(ancho: CGFloat) -> Self {
        ancho >= anchoMinimoEnFila ? .enFila : .apilada
    }
}

struct CabeceraFichaCivitai: View {
    let item: ItemCatalogo
    let ancho: CGFloat
    let cerrar: () -> Void

    private var disposicion: DisposicionCabeceraCivitai { .para(ancho: ancho) }

    var body: some View {
        Group {
            switch disposicion {
            case .enFila:
                HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                    botonVolver.fixedSize()
                    titulo.layoutPriority(1)
                    botonFavorito.fixedSize()
                    enlaceAbrir.fixedSize()
                }
            case .apilada:
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        botonVolver
                        botonFavorito
                        enlaceAbrir
                    }
                    titulo
                }
            }
        }
        .padding(Estilo.espacioMargen)
    }

    private var botonVolver: some View {
        Button(action: cerrar) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.muestraAnterior)
                Text(TextosZona02a.t("comun.resultados"))
            }
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel(TextosZona02a.t("comun.volver-resultados"))
        .tooltipBrida(TextosZona02a.t("civitai.volver-resultados.ayuda"))
    }

    private var botonFavorito: some View {
        FavoritosBoton(proveedor: .civitai, modeloId: item.id,
                       titulo: item.nombre ?? item.id, modalidad: item.modalidad)
    }

    @ViewBuilder
    private var enlaceAbrir: some View {
        if let enlace = PresentacionCatalogo.enlace(item, proveedor: .civitai) {
            // Enlace, no botón: la acción que sale de la app no compite con
            // «Resultados», que es la navegación primaria de la ficha.
            Link(destination: enlace) {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.abrirFuera)
                    Text(TextosZona02a.t("civitai.abrir-en")).underline()
                }
                .font(Estilo.fuente(.boton))
                .foregroundStyle(Estilo.acento)
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            .accessibilityLabel(TextosZona02a.t("civitai.abrir-ficha"))
        }
    }

    private var titulo: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            // Escala de DESIGN.md: el título de la ficha usa el rol de encabezado, con dos
            // líneas como máximo; el nombre completo queda en el tooltip.
            Text(item.nombre ?? item.id)
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .lineLimit(2)
                .truncationMode(.tail)
                .tooltipBrida(item.nombre ?? item.id)
                .accessibilityAddTraits(.isHeader)
            FlujoBrida(espacio: Estilo.espacioControl) {
                if let tipo = item.tipo { InsigniaImagen(InsigniasCivitai.etiquetaTipo(tipo)) }
                if let base = item.versionActual?.baseModel { InsigniaImagen(base) }
                InsigniaModalidad(clave: item.modalidad)
                if let creador = item.creador?.nombre {
                    HStack(spacing: 6) {
                        ImagenCivitai(url: PoliticaImagenes.url(item.creador?.avatar), icono: .creador,
                                      descripcion: TextosZona02a.t("zona02a.fichacivitaiswift.009", String(describing: (creador))), compacta: true,
                                      seccion: "civitai")
                            .frame(width: 20, height: 20)
                        Text(creador).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(TextosZona02a.t("zona02a.fichacivitaiswift.010", String(describing: (creador))))
                }
            }
            ResumenEncajeFicha(item: item, proveedor: .civitai)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Nombre visible de la modalidad del backend; nunca se deduce en la app.
    static func modalidad(_ valor: String) -> String {
        PresentacionModalidad.titulo(valor)
    }
}

struct AvisoFichaCivitai: View {
    let texto: String
    let accion: String?
    let ejecutar: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
            Text(texto).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let accion, let ejecutar { Button(accion, action: ejecutar) }
        }
    }
}

/// Texto que VoiceOver dice al copiar y etiqueta accesible del botón. Función pura:
/// el anuncio y la etiqueta salen del mismo sitio, así que la prueba puede comprobar
/// el texto sin abrir la app ni leer el código fuente.
nonisolated enum AnuncioCopiaBrida {
    /// Lo que se anuncia al copiar: «<etiqueta> copiado».
    static func anuncio(etiqueta: String) -> String { TextosZona02a.t("zona02a.fichacivitaiswift.011", String(describing: (etiqueta))) }

    /// Etiqueta accesible del botón: la acción antes de copiar y el resultado después.
    static func etiquetaAccesible(etiqueta: String, copiado: Bool) -> String {
        copiado ? anuncio(etiqueta: etiqueta) : TextosZona02a.t("zona02a.fichacivitaiswift.003", String(describing: (etiqueta)))
    }
}

/// Copia al portapapeles y confirma con «Copiado» durante un momento.
struct BotonCopiarCivitai: View {
    let texto: String
    let etiqueta: String
    var titulo: String = TextosZona02a.t("zona02a.fichacivitaiswift.004")
    @State private var copiado = false
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(texto, forType: .string)
            AccessibilityNotification.Announcement(AnuncioCopiaBrida.anuncio(etiqueta: etiqueta)).post()
            withAnimation(reducirMovimiento ? nil : MovimientoBrida.muelle(.rapido)) { copiado = true }
        } label: {
            HStack(spacing: 6) {
                IconoPixel(copiado ? .aplicado : .copiar)
                Text(copiado ? TextosZona02a.t("zona02a.fichacivitaiswift.012") : titulo).font(Estilo.fuente(.boton))
                    .contentTransition(.opacity)
            }
        }
        .accessibilityLabel(AnuncioCopiaBrida.etiquetaAccesible(etiqueta: etiqueta, copiado: copiado))
        .task(id: copiado) {
            guard copiado else { return }
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(reducirMovimiento ? nil : MovimientoBrida.muelle(.salida)) { copiado = false }
        }
    }
}

/// Título de bloque dentro de la ficha: etiqueta mono y regla debajo.
struct TituloBloqueCivitai: View {
    let titulo: String
    var detalle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline) {
                Text(titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Estilo.espacioControl)
                if let detalle {
                    Text(detalle).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                }
            }
            ReglaBrida()
        }
    }
}
