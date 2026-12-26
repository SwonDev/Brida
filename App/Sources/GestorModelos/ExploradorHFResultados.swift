//
//  ExploradorHFResultados.swift — resultados de Hugging Face
//
//  Lista y rejilla conmutables con densidad propia. Cada resultado contesta por este orden: qué es, qué hace,
//  cuánto ocupa y si cabe en este Mac. Los tamaños llegan después que la lista (`AlmacenExplorador+Encaje`).
//

import GestorModelosCore
import SwiftUI

/// Resultados HF reutilizando el cursor opaco de `explorar`, en lista o en
/// rejilla.
struct ResultadosHF: View {
    let estado: EstadoListado
    let cargandoMas: Bool
    var seleccionado: String?
    /// Forma y densidad propias de esta sección, recordadas entre sesiones.
    var modo: ModoVistaBrida = .lista
    var densidad: DensidadVistaBrida = .comoda
    @FocusState.Binding var focoResultado: String?
    let abrir: (ItemCatalogo) -> Void
    let cargarMas: () -> Void
    @Environment(GestorVentanasFicha.self) private var gestorFichas
    @State private var ancho = AnchoDeLista.alMontar("hf")

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let nota = estado.notaBusqueda {
                Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if estado.items.isEmpty {
                Text(TextosZona02d.t("explorador.vacio-filtros"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
                switch modo {
                case .lista: lista
                case .rejilla: rejilla
                }
            }
            .rotorDeLista(TextosZona02a.t("zona02a.exploradorhfresultadosswift.002")) { EntradaRotorModalidad.desde(estado.items) }
            pie
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            ancho = $0
            AnchoDeLista.anotar($0, de: "hf")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(modo == .lista ? TextosZona02a.t("zona02a.exploradorhfresultadosswift.003")
                                           : TextosZona02a.t("zona02a.exploradorhfresultadosswift.004"))
    }

    /// Una fila por resultado, con el encaje y la acción en columnas fijas.
    private var lista: some View {
        ListaBrida(estado.items, reciclada: true) { item in
            FilaResultadoHF(item: item, elegida: seleccionado == item.id,
                            densidad: densidad, estrecha: ancho / Estilo.escalaLetra < 560, focoResultado: $focoResultado) { abrir(item) }
            .menuContextualBrida(menuContextual(item))
        }
    }

    /// Rejilla de tarjetas de igual alto.
    private var rejilla: some View {
        FilasRecicladas(estado.items, id: \.id, columnas: columnas, espacio: Estilo.espacioTarjeta,
                        espacioColumnas: Estilo.espacioTarjeta, altoEstimado: 200) { item, _ in
                FilaIgualable(clave: AnyHashable([
                    item.id, seleccionado == item.id ? "si" : "no", densidad.rawValue,
                    PresentacionEncaje.etiqueta(item.encaje), LecturaResultadoHF.aviso(item) ?? "",
                ])) {
                    TarjetaHF(item: item, elegida: seleccionado == item.id,
                              densidad: densidad, abrir: { abrir(item) })
                }
                .equatable()
                .menuContextualBrida(menuContextual(item))
        }
        .zonaDeMenusBrida()
    }

    /// Columnas exactas según el ancho de contenido y la densidad, como el Inventario.
    private var columnas: Int {
        let minimo: CGFloat = densidad == .comoda ? 300 : 248
        return RejillaFilasIguales.columnas(ancho: max(ancho, minimo), minimo: minimo, espacio: Estilo.espacioTarjeta, maximo: 4)
    }

    private func menuContextual(_ item: ItemCatalogo) -> [AccionMenuBrida] {
        [AccionMenuBrida(titulo: TextosZona02a.t("zona02a.exploradorhfresultadosswift.001")) {
            gestorFichas.abrir(IdFichaModelo(origen: .hf, id: IdFichaModelo.clave(item.id),
                                             referencia: item.id, titulo: item.nombre))
        }]
    }

    @ViewBuilder
    private var pie: some View {
        if cargandoMas {
            EstadoCargando(seccion: TextosZona02a.t("zona02a.exploradorhfresultadosswift.005"))
        } else if estado.cursor != nil {
            Button { cargarMas() } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.masResultados)
                    Text(TextosZona02a.t("hf.mas-resultados"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(cargandoMas)
            .accessibilityLabel(TextosZona02a.t("hf.cargar-siguiente"))
        }
    }
}

/// Lo que se lee de un resultado sin abrirlo. Formato, licencia y repositorio viajan en el tooltip y la ficha.
enum LecturaResultadoHF {
    /// «de unsloth · 6,1 M descargas · actualizado hace 46 días»: de quién es, cuánta gente lo usa y si está al día. El
    /// mismo modelo lo publican varios, y sin su autor dos filas parecen la misma.
    static func datos(_ item: ItemCatalogo) -> String {
        [autor(item.id).map { TextosZona02a.t("hf.de-autor", $0) },
         item.descargas.map { TextosZona02a.t("zona02a.exploradorhfresultadosswift.012", DetalleHF.compacto($0)) },
         FormatoNumeros.parsearFecha(item.actualizado).map {
             TextosZona02a.t("zona02a.exploradorhfresultadosswift.015", MarcaFrescura.antiguedad($0))
         }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func autor(_ repo: String) -> String? {
        let partes = repo.split(separator: "/")
        return partes.count == 2 ? String(partes[0]) : nil
    }

    /// Lo que hay que saber antes de descargar y no se ve en el resto de la fila: que se baja otra versión, o por qué no
    /// se puede bajar ninguna.
    static func aviso(_ item: ItemCatalogo) -> String? {
        guard item.instaladoItem != true else { return nil }
        if let mio = item.otraVersionDe { return TextosZona02a.t("hf.otra-version-de", mio) }
        guard let encaje = item.encaje else { return nil }
        if encaje.version != nil || encaje.buscaVersion == true || !encaje.admiteDescarga { return PresentacionEncaje.explicacion(encaje) }
        return nil
    }

    static func detalle(_ item: ItemCatalogo) -> String {
        let lineas = MarkdownSaneado.lineas(item.modelCardMarkdown).prefix(2).map(\.texto).joined(separator: " ")
        return [item.id, DetalleHF.linea(item), lineas].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func etiqueta(_ item: ItemCatalogo) -> String {
        [NombreModelo.visible(item.id).nombre, ParaQueSirve.frase(item, proveedor: .hf),
         PresentacionEncaje.etiqueta(item.encaje), aviso(item), datos(item),
         item.instaladoItem == true ? TextosZona02a.t("zona02a.exploradorhfresultadosswift.019") : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// Fila de un modelo de fuera: qué es y qué hace a la izquierda; cuánto ocupa, si cabe y «Descargar» a la derecha. La misma
/// en Hugging Face y en Favoritos, que le añade su menú.
struct FilaResultadoHF<Extra: View>: View {
    let item: ItemCatalogo
    /// Lo que solo sabe quien la enseña: el nombre que le puso la persona, dónde lo guardó o que no es de Hugging Face.
    var propio = Propio()
    let elegida: Bool
    var densidad: DensidadVistaBrida = .comoda
    /// Con la ficha abierta no queda sitio para columnas: el encaje y la acción pasan debajo.
    var estrecha = false
    @FocusState.Binding var focoResultado: String?
    let abrir: () -> Void
    @ViewBuilder let extra: Extra

    struct Propio {
        var proveedor = ProveedorCatalogo.hf
        var nombre: String?
        var nota: String?
    }

    @Environment(\.isEnabled) private var habilitado
    @State private var encima = false
    private var enfocada: Bool { focoResultado == item.id }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                Button(action: abrir) { identidad }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -4))
                    .focused($focoResultado, equals: item.id)
                    .disabled(!habilitado)
                    .tooltipBrida(alPasar: { LecturaResultadoHF.detalle(item) })
                    .accessibilityLabel(propio.nombre == nil && propio.proveedor == .hf ? LecturaResultadoHF.etiqueta(item)
                                        : [nombre, ParaQueSirve.siSeSabe(item, proveedor: propio.proveedor), propio.nota]
                                            .compactMap(\.self).joined(separator: ", "))
                    .accessibilityHint(TextosZona02a.t("hf.pista-tooltip"))
                    .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
                EnDosTiempos {
                    HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                        FavoritosBoton(proveedor: propio.proveedor == .hf ? .hf : .civitai, modeloId: item.id, titulo: nombre,
                                       modalidad: item.modalidad, compacto: true)
                        if !estrecha {
                            encaje.frame(width: EncajeVista.anchoColumna, alignment: .trailing)
                            accion.frame(width: AccionResultadoHF.ancho, alignment: .trailing)
                        }
                    }
                }
                extra
            }
            if estrecha {
                HStack(spacing: Estilo.espacioControl) {
                    encaje
                    Spacer(minLength: 0)
                    accion
                }
                .padding(.leading, 32 + Estilo.espacioGrupo)
            }
        }
        .fondoDeFila(elegida, vuelo: .alrededor(Estilo.espacioControl, vertical: Estilo.espacioControl - 2))
        .onHover { encima = $0 }
    }

    private var nombre: String { propio.nombre ?? NombreModelo.visible(item.id).nombre }

    /// En Civitai si cabe depende de la versión que se elija, y eso se ve en su ficha.
    @ViewBuilder
    private var encaje: some View {
        if propio.proveedor == .hf { EncajeVista(encaje: item.encaje, enLinea: estrecha) } else { Color.clear.frame(height: 1) }
    }

    @ViewBuilder
    private var accion: some View {
        if propio.proveedor == .hf {
            AccionResultadoHF(item: item, abrir: abrir)
        } else {
            Button(TextosZona02a.t("hf.ver-ficha"), action: abrir)
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                .fixedSize()
                .accessibilityLabel("\(TextosZona02a.t("hf.ver-ficha")): \(nombre)")
        }
    }

    private var identidad: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            IconoModelo(id: item.id, tamano: 32, nombre: item.nombre ?? item.id)
            VStack(alignment: .leading, spacing: densidad == .comoda ? Estilo.espacioMicro : 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(nombre)
                        .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                        .lineLimit(1).truncationMode(.middle)
                    FlechaAbrir(visible: encima || enfocada)
                }
                if let sirve = ParaQueSirve.siSeSabe(item, proveedor: propio.proveedor) {
                    Text(sirve)
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .lineLimit(estrecha ? 2 : 1).multilineTextAlignment(.leading)
                }
                if let aviso = LecturaResultadoHF.aviso(item) {
                    Text(aviso).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                let datos = [propio.proveedor == .hf ? LecturaResultadoHF.datos(item) : propio.proveedor.titulo, propio.nota]
                    .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
                if densidad == .comoda, !datos.isEmpty {
                    Text(datos)
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

extension FilaResultadoHF where Extra == EmptyView {
    init(item: ItemCatalogo, elegida: Bool, densidad: DensidadVistaBrida = .comoda, estrecha: Bool = false,
         focoResultado: FocusState<String?>.Binding, abrir: @escaping () -> Void) {
        self.init(item: item, elegida: elegida, densidad: densidad, estrecha: estrecha, focoResultado: focoResultado,
                  abrir: abrir) { EmptyView() }
    }
}

/// Que está instalado o lo que se puede hacer con él. Siempre en el mismo sitio.
struct AccionResultadoHF: View {
    let item: ItemCatalogo
    let abrir: () -> Void
    static let ancho: CGFloat = 104

    var body: some View {
        // Otra versión de un modelo que ya se tiene se puede bajar desde su ficha.
        if item.instaladoItem == true {
            InsigniaBrida(TextosZona02a.t("zona02a.exploradorhfresultadosswift.011"), tono: .activo)
        } else if item.otraVersionDe != nil {
            InsigniaBrida(TextosZona02a.t("hf.tienes-otra"), tono: .neutro)
        } else {
            DescargarOVerFicha(proveedor: .hf, item: item, abrir: abrir)
        }
    }
}

/// Tarjeta de la rejilla: lo mismo que la fila, con el nombre en dos líneas y el aire de la densidad.
struct TarjetaHF: View {
    let item: ItemCatalogo
    let elegida: Bool
    var densidad: DensidadVistaBrida = .comoda
    let abrir: () -> Void

    @Environment(\.isEnabled) private var habilitado
    @State private var encima = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: abrir) { contenido }
                .buttonStyle(EstiloBotonPlanoBrida())
                .disabled(!habilitado)
                .tooltipBrida(alPasar: { LecturaResultadoHF.detalle(item) })
                .accessibilityLabel(LecturaResultadoHF.etiqueta(item))
                .accessibilityHint(TextosZona02a.t("hf.pista-tooltip"))
                .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
            HStack(alignment: .bottom, spacing: Estilo.espacioControl) {
                EncajeVista(encaje: item.encaje, alineacion: .leading)
                Spacer(minLength: 0)
                AccionResultadoHF(item: item, abrir: abrir)
            }
            .padding([.horizontal, .bottom], densidad.aire)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Estilo.superficie, in: Estilo.forma(.control))
        .overlay {
            Estilo.forma(.control).strokeBorder(elegida ? Estilo.bordeControl : Estilo.linea, lineWidth: 1).allowsHitTesting(false)
        }
        .onHover { encima = $0 }
    }

    private var contenido: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                IconoModelo(id: item.id, tamano: densidad.ladoIcono, nombre: item.nombre ?? item.id)
                Text(NombreModelo.visible(item.id).nombre)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                FavoritosBoton(proveedor: .hf, modeloId: item.id,
                               titulo: item.nombre ?? item.id,
                               modalidad: item.modalidad, compacto: true)
                FlechaAbrir(visible: encima)
            }
            Text(ParaQueSirve.frase(item, proveedor: .hf))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .lineLimit(2).multilineTextAlignment(.leading)
            if let aviso = LecturaResultadoHF.aviso(item) {
                Text(aviso).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            Text(LecturaResultadoHF.datos(item))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(2)
        }
        .padding(densidad.aire)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

/// Métricas de un resultado HF, de la línea más completa a la más corta. La
/// fila usa la primera que cabe; la tarjeta, las mismas cifras por separado.
enum DetalleHF {
    /// tarea · 27,8B · actualizado hace 3 h · 6,1 M descargas · 21,7 K me gusta · licencia apache-2.0
    ///
    /// Son cadenas para el tooltip y la etiqueta accesible, no una fila de la
    /// interfaz: aquí las cifras van con su palabra y no con un carácter que
    /// hiciera de icono.
    static func linea(_ item: ItemCatalogo) -> String { variantes(item).first ?? "" }

    /// De la más completa a la más corta; se quitan por orden licencia, «me
    /// gusta» y antigüedad antes de recortar.
    static func variantes(_ item: ItemCatalogo) -> [String] {
        let presentacion = PresentacionHF(item: item)
        var base: [String] = []
        // Formato y cuantización dejan de competir con el nombre en la fila y
        // se leen aquí, antes de la tarea y las cifras.
        if let formato = formatoCuantizacion(item) { base.append(formato) }
        if let tarea = item.tarea, !tarea.isEmpty { base.append(tarea) }
        if let parametros = presentacion.parametros { base.append(parametros) }
        let antiguedad = FormatoNumeros.parsearFecha(item.actualizado)
            .map { TextosZona02a.t("zona02a.exploradorhfresultadosswift.015", String(describing: (MarcaFrescura.antiguedad($0)))) }
        let descargas = item.descargas.map { TextosZona02a.t("zona02a.exploradorhfresultadosswift.012", String(describing: (compacto($0)))) }
        let likes = item.likes.map { TextosZona02a.t("zona02a.exploradorhfresultadosswift.018", String(describing: (compacto($0)))) }
        let licencia = item.licenciaHf.flatMap { $0.isEmpty ? nil : TextosZona02a.t("zona02a.exploradorhfresultadosswift.016", String(describing: ($0))) }
        let completa = base + [antiguedad, descargas, likes, licencia].compactMap { $0 }
        let sinLicencia = base + [antiguedad, descargas, likes].compactMap { $0 }
        let sinLikes = base + [antiguedad, descargas].compactMap { $0 }
        let minima = base + [descargas].compactMap { $0 }
        var vistas: Set<String> = []
        return [completa, sinLicencia, sinLikes, minima]
            .map { $0.joined(separator: " · ") }
            .filter { !$0.isEmpty && vistas.insert($0).inserted }
    }

    /// Formato y cuantización en texto, sin chips que envuelvan la fila.
    static func formatoCuantizacion(_ item: ItemCatalogo) -> String? {
        let textos = InsigniasModelo.desde(
            id: item.id, nombre: item.nombre, cuantizaciones: item.cuantizaciones
        ).insignias.map(\.texto)
        var vistos: Set<String> = []
        let únicos = textos.filter { vistos.insert($0).inserted }
        guard !únicos.isEmpty else { return nil }
        return únicos.prefix(2).joined(separator: " · ")
    }

    /// Cifras del Hub en K/M con un decimal como mucho y locale español.
    static func compacto(_ valor: Int) -> String {
        let magnitud = abs(valor)
        if magnitud >= 1_000_000 {
            return "\(FormatoNumeros.decimal(Double(valor) / 1_000_000, fraccion: 0...1)) M"
        }
        if magnitud >= 1000 {
            return "\(FormatoNumeros.decimal(Double(valor) / 1000, fraccion: 0...1)) K"
        }
        return FormatoNumeros.entero(valor)
    }
}
