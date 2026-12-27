//
//  VistaFichaMarcadorX.swift — ficha de un guardado: qué cuenta, qué nombra, dónde lo dice y adónde lleva
//
//  Se abre bajo su fila. Todo el texto es dato: ni la publicación ni lo que se dedujo de ella conducen la app.
//  Los botones llevan a una sección de Brida o abren un enlace HTTPS en el navegador, siempre con un clic.
//  Aquí no se descarga ni se instala nada.
//

import GestorModelosCore
import SwiftUI

struct VistaFichaMarcadorX: View {
    let elemento: ElementoX
    let modelo: ModeloX
    let analizador: AnalizadorGuardadosX
    /// Abre el Asistente al lado, con esta publicación delante.
    var alPreguntar: () -> Void = {}
    var alEtiquetar: () -> Void = {}
    /// Cierra la ficha y devuelve el foco a su fila.
    let alCerrar: () -> Void

    /// Se lee como un texto, no de lado a lado de la ventana.
    private static let ancho: CGFloat = 560
    private static let anchoLateral: CGFloat = 220
    /// Ancho de la columna de pares clave-valor.
    private static let anchoClave: CGFloat = 110
    private static let otraColeccion = "\u{0}otra"

    @State private var grafo = EstadoGrafoFicha()
    @State private var nuevaColeccion: String?
    @State private var falloColeccion: String?
    /// Lo que se está escribiendo en la nota; `nil` si no se está editando.
    @State private var nota: String?
    /// Lo que se encontró al leer su página en X.
    @State private var lectura: String?
    private let completador = CompletadorX.compartido
    @Environment(EstadoSecciones.self) private var secciones
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?

    private var marcador: MarcadorBridaX? { elemento.marcador }
    private var idGrafo: String { "hallazgo:\(elemento.raiz.urlCanonica)" }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            cabecera
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Estilo.espacioSeccion) {
                    VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) { publicacion; ReglaBrida(); loQueNombra }
                        .frame(minWidth: 460, maxWidth: Self.ancho, alignment: .leading)
                    lateral.frame(width: Self.anchoLateral, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) { publicacion; lateral; ReglaBrida(); loQueNombra }
                    .frame(maxWidth: Self.ancho, alignment: .leading)
            }
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cajaBrida()
        .padding(.bottom, Estilo.espacioTarjeta)
        .task(id: marcador?.actualizado) {
            guard !ArgumentosCaptura.esCaptura else { return }
            await grafo.reintentar(idGrafo)
            if let almacen, almacen.motoresCatalogo.valor == nil, marcador?.entidades.contains(where: { $0.tipo == .motor }) == true {
                await almacen.cargarMotores()
            }
        }
        .accessibilityIdentifier("ficha-marcador-x")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ModeloX.frase("ficha", autor: elemento.raiz.usuario) {
            TextosBrida.texto("x.ficha.etiqueta", respaldo: "Ficha del guardado de @%@", causa: $0)
        })
    }

    /// Lo que pone la persona: su nota y dónde la tiene.
    private var lateral: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            laNota
            etiquetas
            categorias
            ordenacion
        }
    }

    // MARK: - La publicación

    private var cabecera: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            Button(TextosZona02e.t("x.chat.preguntar"), action: alPreguntar)
                .buttonStyle(.bridaPrimario)
            Button(TextosBrida.texto("x.ficha.abrir-en-x", respaldo: "Abrir en X")) { abrir(elemento.raiz.urlCanonica) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(ModeloX.frase("abrir-publicacion", autor: elemento.raiz.usuario) {
                    TextosBrida.texto("x.ficha.abrir-publicacion",
                                      respaldo: "Abrir la publicación de @%@ en el navegador", causa: $0)
                })
            if elemento.respuestas.isEmpty {
                Button(TextosZona02e.t(elemento.soloEnlace ? "x.completar" : "x.completar.hilo"), action: completar)
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02e.t("x.completar.ayuda"))
                    .disabled(completador.leyendo != nil)
            }
            BotonFavoritaX(favorita: marcador?.favorita == true) {
                Task { falloColeccion = await modelo.destacar([elemento.id], marcador?.favorita != true) }
            }
            Button(TextosBrida.texto("x.ficha.cerrar", respaldo: "Cerrar")) { alCerrar() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosBrida.texto("x.ficha.cerrar-ficha",
                                                      respaldo: "Cerrar la ficha y volver a la lista"))
        }
    }

    private func completar() {
        lectura = nil
        Task {
            let resultado = await completador.leer(elemento)
            await modelo.cargar()
            lectura = switch resultado {
            case .leida(nuevos: 0): TextosZona02e.t("x.completar.nada")
            // Lo nuevo se ve: no hay que decirlo.
            case .leida: nil
            case .noAparece: TextosZona02e.t("x.completar.no-aparece")
            case .ocupado: TextosZona02e.t("x.completar.ocupado")
            case let .fallo(causa): causa
            }
            if resultado != .ocupado { analizador.solicitar() }
        }
    }

    private var procedencia: String {
        let guardado = TextosBrida.texto("x.ficha.guardado-el", respaldo: "Guardado el %@",
                                         causa: FormatoNumeros.fecha(elemento.procedencia.capturadaEn))
        let publicado = elemento.raiz.fecha.map { TextosZona02e.t("x.ficha.publicado-el", FormatoNumeros.fecha($0)) }
        return [guardado, publicado, PresentacionMarcadorX.etiquetaOrigen(elemento.procedencia.origen)]
            .compactMap(\.self).joined(separator: " · ")
    }

    @ViewBuilder
    private var publicacion: some View {
        Text(procedencia).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
        if elemento.fueraDeX == true {
            Text(TextosZona02e.t("x.fuera.ficha")).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
        }
        if completador.leyendo == elemento.id {
            InsigniaBrida(TextosZona02e.t("x.completar.leyendo"), tono: .trabajando)
        } else if let lectura {
            Text(lectura).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
        }
        if elemento.soloEnlace {
            Text(TextosZona02e.t("x.solo-enlace.ayuda"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                ForEach(Array(elemento.publicaciones.enumerated()), id: \.offset) { _, publicacion in
                    if !publicacion.texto.isEmpty {
                        Text(verbatim: publicacion.texto).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                            .seleccionBrida()
                    }
                    if let cita = publicacion.cita { citada(cita) }
                }
                if !elemento.imagenes.isEmpty {
                    MediosFichaX(medios: elemento.imagenes) { abrir(elemento.raiz.urlCanonica) }
                }
                ForEach(enlaces, id: \.self) { enlace in filaEnlace(enlace) }
            }
        }
    }

    /// La publicación a la que esta responde o que comenta.
    private func citada(_ cita: CitaX) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(TextosZona02e.t("x.ficha.cita-a", ModeloX.autor(cita.usuario)))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                Spacer(minLength: 0)
                Button(TextosZona02d.t("comun.abrir")) { abrir(cita.urlCanonica) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02e.t("x.ficha.abrir-direccion", cita.urlCanonica))
            }
            Text(verbatim: cita.texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true).seleccionBrida()
        }
        .padding(.leading, Estilo.espacioGrupo)
        .overlay(alignment: .leading) { Rectangle().fill(Estilo.lineaFuerte).frame(width: 2) }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Las etiquetas

    /// Con un clic se ve todo lo que lleva la misma.
    private var etiquetas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02e.t("x.etiquetas"))
            let suyas = marcador?.etiquetas ?? []
            if suyas.isEmpty {
                Text(TextosZona02e.t("x.etiquetas.sin")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            } else {
                FlujoBrida(espacio: Estilo.espacioControl) {
                    ForEach(suyas, id: \.self) { etiqueta in
                        Button { modelo.filtros = FiltrosX(etiquetas: [etiqueta]) } label: {
                            Text(verbatim: "#\(etiqueta)").font(Estilo.procedencia).foregroundStyle(Estilo.textoCuerpo)
                                .padding(.horizontal, Estilo.espacioControl).padding(.vertical, Estilo.espacioMicro)
                                .background { CaraControl(reposo: Estilo.relleno) }
                        }
                        .buttonStyle(EstiloBotonPlanoBrida())
                        .tooltipBrida(TextosZona02e.t("x.etiquetas.ver", etiqueta))
                    }
                }
            }
            Button(TextosZona02e.t("x.etiquetas.cambiar"), action: alEtiquetar).buttonStyle(.bridaSecundario)
        }
    }

    // MARK: - La nota

    @ViewBuilder
    private var laNota: some View {
        if let nota {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                CampoTextoBrida(TextosZona02e.t("x.nota.ejemplo"), texto: Binding(get: { nota }, set: { self.nota = $0 }), lineas: 3...10)
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02e.t("x.nota.guardar")) { guardarNota(nota) }
                    Button(TextosZona02d.t("comun.cancelar")) { self.nota = nil }
                }
                .buttonStyle(.bridaSecundario)
            }
        } else {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if let suya = marcador?.nota {
                    EtiquetaBrida(TextosZona02e.t("x.nota"))
                    Text(verbatim: suya).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true).seleccionBrida()
                }
                Button(TextosZona02e.t(marcador?.nota == nil ? "x.nota.anadir" : "x.nota.editar")) { nota = marcador?.nota ?? "" }
                    .buttonStyle(.bridaSecundario)
            }
        }
    }

    private func guardarNota(_ texto: String) {
        Task {
            falloColeccion = await modelo.anotar(elemento, texto)
            if falloColeccion == nil { nota = nil }
        }
    }

    /// Los enlaces que no están ya en lo que nombra la publicación.
    private var enlaces: [EnlaceX] {
        let nombrados = Set((marcador?.entidades ?? []).flatMap(\.urlsFuente).map { $0.lowercased() })
        var vistos = Set<URL>()
        return elemento.publicaciones.flatMap(\.enlaces).filter {
            !nombrados.contains($0.url.absoluteString.lowercased()) && vistos.insert($0.url).inserted
        }
    }

    private func filaEnlace(_ enlace: EnlaceX) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(verbatim: enlace.url.absoluteString).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 420, alignment: .leading)
            if let url = Self.urlSegura(enlace.url.absoluteString) {
                Button(TextosZona02d.t("comun.abrir")) { modelo.abrirEnlace(url) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02e.t("x.ficha.abrir-direccion", enlace.url.absoluteString))
            } else {
                Text(TextosZona02d.t("x.ficha.enlace-no-seguro")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    // MARK: - Tema y colección

    private var ordenacion: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("comun.coleccion"))
            MenuBrida(TextosZona02d.t("comun.coleccion"), opciones: opcionesColeccion, seleccion: Binding(
                get: { ModeloX.coleccion(elemento) },
                set: { elegida in
                    falloColeccion = nil
                    if elegida == Self.otraColeccion { nuevaColeccion = "" } else { mover(a: elegida) }
                }), mostrarEtiqueta: false, ajustaAlAncho: true)
            if let nuevaColeccion {
                FlujoBrida(espacio: Estilo.espacioControl) {
                    CampoTextoBrida(TextosZona02d.t("favoritos.nombre-coleccion"), texto: Binding(
                        get: { nuevaColeccion }, set: { self.nuevaColeccion = $0 }))
                        .frame(maxWidth: 280)
                        .onSubmit { mover(a: nuevaColeccion) }
                    Button(TextosZona02e.t("x.coleccion.mover")) { mover(a: nuevaColeccion) }
                        .buttonStyle(.bridaSecundario)
                        .disabled(ocupada || nuevaColeccion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(TextosZona02d.t("comun.cancelar")) { self.nuevaColeccion = nil }
                        .buttonStyle(.bridaSecundario)
                }
            }
        }
    }

    /// En cuáles está, y un menú para ponerla o quitarla a mano.
    @ViewBuilder
    private var categorias: some View {
        let suyas = modelo.categoriasDe[elemento.id] ?? []
        let nombres = modelo.categorias.filter { suyas.contains($0.id) }.map(\.titulo)
        if let falloColeccion {
            Text(falloColeccion).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02e.t("x.categorias"))
            Text(nombres.isEmpty ? TextosZona02e.t("x.categoria.ninguna") : nombres.joined(separator: ", "))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if !modelo.categorias.isEmpty {
                MenuAccionesBrida(TextosZona02e.t("x.categoria.cambiar"), acciones: modelo.categorias.map { categoria in
                    let dentro = suyas.contains(categoria.id)
                    return AccionMenuBrida(titulo: categoria.titulo, marcada: dentro) {
                        Task { falloColeccion = await modelo.poner(elemento, en: categoria.id, !dentro) }
                    }
                })
            }
        }
    }

    private var opcionesColeccion: [(valor: String, titulo: String)] {
        var opciones = modelo.colecciones.map { ($0.nombre, $0.titulo) }
        if !opciones.contains(where: { $0.0 == ColeccionX.porOmision }) {
            opciones.insert((ColeccionX.porOmision, ColeccionX.titulo(ColeccionX.porOmision)), at: 0)
        }
        return opciones + [(Self.otraColeccion, TextosZona02e.t("x.coleccion.nueva"))]
    }

    private var ocupada: Bool { modelo.acciones.enVuelo(elemento.id.uuidString) }

    private func mover(a coleccion: String) {
        guard !ocupada else { return }
        Task {
            falloColeccion = await modelo.mover(elemento, a: coleccion)
            if falloColeccion == nil { nuevaColeccion = nil }
        }
    }

    // MARK: - Lo que nombra

    private var loQueNombra: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02e.t("x.ficha.lo-que-nombra"))
                Spacer(minLength: 0)
                if puedeRepetir {
                    Button(TextosZona02e.t("x.ficha.volver-a-leer")) {
                        Task { falloColeccion = await modelo.repetir(elemento, con: analizador) }
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(ocupada)
                }
            }
            if let situacion {
                Text(situacion).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            instalados
            ForEach(Array((marcador?.entidades ?? []).enumerated()), id: \.offset) { _, entidad in
                tarjeta(entidad)
            }
        }
    }

    private var puedeRepetir: Bool {
        guard !elemento.soloEnlace, analizador.analizando != elemento.id else { return false }
        return marcador.map { $0.investigacion != .pendiente } ?? false
    }

    /// Qué falta o qué pasó, en una frase; `nil` si lo que hay debajo ya lo dice todo.
    private var situacion: String? {
        if analizador.analizando == elemento.id { return TextosZona02e.t("x.situacion.leyendo") }
        switch marcador?.investigacion ?? .pendiente {
        case .pendiente, .enCurso:
            return switch analizador.espera {
            case .sinModelo: TextosZona02e.t("x.situacion.sin-modelo")
            case .ocupado: TextosZona02e.t("x.situacion.ocupado")
            case .averiado: TextosZona02e.t("x.situacion.averiado")
            case nil: TextosZona02e.t("x.situacion.en-cola")
            }
        case .error: return TextosZona02e.t("x.situacion.error")
        case .descartada: return TextosZona02e.t("x.situacion.descartada")
        case .completa, .parcial:
            return marcador?.entidades.isEmpty == false || elemento.soloEnlace ? nil : TextosZona02e.t("x.situacion.nada")
        }
    }

    /// Los modelos de este Mac de los que habla la publicación, según el grafo.
    @ViewBuilder
    private var instalados: some View {
        let modelos = (grafo.relacionesGrafo[idGrafo] ?? []).map(\.nodo).filter { $0.id.hasPrefix("modelo:") }
        if !modelos.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(TextosZona02e.t("x.ficha.lo-tienes")).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                ForEach(modelos, id: \.id) { nodo in
                    let id = String(nodo.id.dropFirst("modelo:".count))
                    Button(TextosZona02e.t("x.ficha.ver-modelo", NombreModelo.visible(nodo.etiqueta ?? id).nombre)) { ir(a: "inventario", id) }
                        .buttonStyle(.bridaSecundario)
                }
            }
        }
    }

    private func tarjeta(_ entidad: EntidadX) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(verbatim: entidad.nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                Text(PresentacionMarcadorX.etiquetaTipo(entidad.tipo))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            if let descripcion = entidad.investigacion.descripcion {
                Text(verbatim: descripcion).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true).seleccionBrida()
            }
            if let cifras = Self.cifras(entidad.investigacion) {
                Text(cifras).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
            }
            ForEach(Array(entidad.evidencia.prefix(1).enumerated()), id: \.offset) { _, evidencia in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(TextosBrida.texto("x.ficha.evidencia", respaldo: "«%@»", causa: evidencia.texto))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    // De la propia publicación no hace falta enlace: está arriba.
                    if evidencia.url != elemento.raiz.urlCanonica, let url = Self.urlSegura(evidencia.url) {
                        Button(TextosZona02e.t("x.ficha.donde-lo-dice")) { modelo.abrirEnlace(url) }
                            .buttonStyle(.bridaSecundario)
                    }
                }
            }
            Text(comprobacion(entidad)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                if let destino = Self.destino(entidad, motores: almacen?.motoresCatalogo.valor?.motores.map(\.id) ?? []) {
                    Button(destino.titulo) { ir(a: destino.seccion, destino.consulta) }.buttonStyle(.bridaSecundario)
                }
                if let enlace = entidad.urlsFuente.first, let url = Self.urlSegura(enlace) {
                    Button(TextosZona02e.t("x.ficha.abrir-pagina")) { modelo.abrirEnlace(url) }
                        .buttonStyle(.bridaSecundario)
                    if let orden = Self.ordenDeClonar(url) {
                        Button(TextosZona02e.t("x.ficha.copiar-clone")) { modelo.copiar(orden, dicho: TextosZona02e.t("x.ficha.clone-copiado")) }
                            .buttonStyle(.bridaSecundario)
                            .tooltipBrida(orden)
                    }
                }
            }
            if entidad.comprobada, entidad.tipo != .tecnica {
                DesplegableBrida(TextosZona02e.t("x.ficha.datos-fuente")) { datosDeLaFuente(entidad) }
            }
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
    }

    /// Cuánta gente lo sigue y en qué está escrito, según el propio repositorio.
    static func cifras(_ ficha: FichaInvestigadaX) -> String? {
        let partes = [ficha.estrellas.map { ModeloX.cuantas("x.ficha.estrellas", $0) }, ficha.lenguaje, ficha.licenciaSpdx.valor].compactMap(\.self)
        return ficha.estrellas == nil && ficha.lenguaje == nil ? nil : partes.joined(separator: " · ")
    }

    /// Lo que se pega en el terminal para tener el repositorio. El enlace lo escribió un desconocido: solo vale si es
    /// exactamente un repositorio de GitHub, sin nada que el terminal pudiera entender como otra orden.
    static func ordenDeClonar(_ url: URL) -> String? {
        guard url.scheme == "https", url.host?.lowercased() == "github.com", url.query == nil, url.fragment == nil,
              let partes = url.path.wholeMatch(of: /\/([A-Za-z0-9][A-Za-z0-9-]{0,38})\/([A-Za-z0-9_][A-Za-z0-9._-]{0,99})\/?/) else { return nil }
        let nombre = partes.2.hasSuffix(".git") ? partes.2.dropLast(4) : partes.2
        return "git clone https://github.com/\(partes.1)/\(nombre).git"
    }

    private func comprobacion(_ entidad: EntidadX) -> String {
        guard entidad.enlazada else { return TextosZona02e.t("x.comprobacion.sin-enlace") }
        let sitio = entidad.urlsFuente.first.flatMap(URL.init(string:))?.host ?? ""
        if entidad.comprobada { return TextosZona02e.t("x.comprobacion.existe", sitio) }
        return marcador?.sinComprobar == true ? TextosZona02e.t("x.comprobacion.pendiente", sitio)
            : TextosZona02e.t("x.comprobacion.no-encontrado", sitio)
    }

    private func datosDeLaFuente(_ entidad: EntidadX) -> some View {
        let ficha = entidad.investigacion
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            filaDato(TextosZona02d.t("x.ficha.repositorio"), ficha.repositorio.valor)
            filaDato(TextosZona02d.t("comun.licencia"), ficha.licenciaSpdx.valor)
            if let nota = PresentacionMarcadorX.notaLicencia(ficha.licenciaSpdx.valor) {
                Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
            }
            if let bytes = ficha.bytes.valor { filaDato(TextosZona02d.t("x.ficha.tamano"), FormatoNumeros.bytes(bytes)) }
            Text(TextosZona02d.t("x.ficha.apple-silicon",
                                 PresentacionMarcadorX.etiquetaSoporte(ficha.appleSilicon.mlx),
                                 PresentacionMarcadorX.etiquetaSoporte(ficha.appleSilicon.llamaCpp)))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
            Text(TextosBrida.texto("x.ficha.vigencia", respaldo: "Vigencia: %@",
                                   causa: PresentacionMarcadorX.etiquetaVigencia(ficha.vigencia.estado)))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
        }
        .padding(.top, Estilo.espacioControl)
    }

    private func filaDato(_ clave: String, _ valor: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(clave).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .frame(width: Self.anchoClave, alignment: .leading)
            Text(verbatim: PresentacionMarcadorX.valorODesconocido(valor)).font(Estilo.descripcion)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Adónde lleva

    struct Destino: Equatable {
        let seccion: String
        let consulta: String
        let titulo: String
    }

    /// La sección de Brida que enseña esa entidad. Una herramienta, un artículo o un motor que Brida no conoce solo
    /// tienen su enlace.
    static func destino(_ entidad: EntidadX, motores: [String]) -> Destino? {
        let deCivitai = entidad.sitio == "civitai.com"
        // Si está enlazada, manda el sitio: un repositorio de GitHub no se busca en Hugging Face.
        let tipo = entidad.posibles.contains(entidad.tipo) ? entidad.tipo : entidad.posibles.first
        switch tipo {
        case .motor:
            // La sección se abre por el identificador del motor, no por cómo lo escriba quien publica.
            let nombre = TextoAjenoX.clave(entidad.nombre)
            return motores.first { id in
                nombre == TextoAjenoX.clave(id) || PresentacionEvento.motorPresentado(id).map(TextoAjenoX.clave) == nombre
            }.map { Destino(seccion: "motores", consulta: $0, titulo: TextosZona02e.t("x.ficha.ver-motores")) }
        case .modelo where deCivitai, .lora where deCivitai:
            return Destino(seccion: "civitai", consulta: entidad.nombre, titulo: TextosZona02e.t("x.ficha.buscar-civitai"))
        case .modelo, .lora:
            return Destino(seccion: "hf", consulta: entidad.enlazada ? entidad.canonicalId : entidad.nombre,
                           titulo: TextosZona02e.t("x.ficha.buscar-hf"))
        case .herramienta, .tecnica, nil:
            return nil
        }
    }

    private func ir(a seccion: String, _ consulta: String) {
        secciones.ir(a: seccion, consulta: consulta, desde: EstadoSecciones.GuardadoDeOrigen(
            id: elemento.id, titulo: VistaXGuardados.titular(elemento)))
    }

    private func abrir(_ texto: String) {
        guard let url = Self.urlSegura(texto) else { return }
        modelo.abrirEnlace(url)
    }

    /// La misma comprobación que `ModeloX.abrirEnlace`, para no ofrecer un botón que
    /// el modelo rechazaría: solo HTTPS con host.
    private static func urlSegura(_ texto: String) -> URL? {
        guard let url = URL(string: texto), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
