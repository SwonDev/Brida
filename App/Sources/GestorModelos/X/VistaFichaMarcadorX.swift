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
    /// Cierra la ficha y devuelve el foco a su fila.
    let alCerrar: () -> Void

    /// Ancho de la columna de pares clave-valor.
    private static let anchoClave: CGFloat = 110
    private static let otraColeccion = "\u{0}otra"

    @State private var grafo = EstadoGrafoFicha()
    @State private var nuevaColeccion: String?
    @State private var falloColeccion: String?
    @Environment(EstadoSecciones.self) private var secciones
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?

    private var marcador: MarcadorBridaX? { elemento.marcador }
    private var idGrafo: String { "hallazgo:\(elemento.raiz.urlCanonica)" }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            cabecera
            publicacion
            ordenacion
            ReglaBrida()
            loQueNombra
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

    // MARK: - La publicación

    private var cabecera: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(ModeloX.autor(elemento.raiz.usuario))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                Text(procedencia).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosBrida.texto("x.ficha.abrir-en-x", respaldo: "Abrir en X")) { abrir(elemento.raiz.urlCanonica) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(ModeloX.frase("abrir-publicacion", autor: elemento.raiz.usuario) {
                    TextosBrida.texto("x.ficha.abrir-publicacion",
                                      respaldo: "Abrir la publicación de @%@ en el navegador", causa: $0)
                })
            Button(TextosBrida.texto("x.ficha.cerrar", respaldo: "Cerrar")) { alCerrar() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosBrida.texto("x.ficha.cerrar-ficha",
                                                      respaldo: "Cerrar la ficha y volver a la lista"))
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
                }
                ForEach(enlaces, id: \.self) { enlace in filaEnlace(enlace) }
            }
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
            HStack(spacing: Estilo.espacioGrupo) {
                Text(TextosZona02e.t("x.ficha.tema", ModeloX.tema(elemento).titulo))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                MenuBrida(TextosZona02d.t("comun.coleccion"), opciones: opcionesColeccion, seleccion: Binding(
                    get: { ModeloX.coleccion(elemento) },
                    set: { elegida in
                        falloColeccion = nil
                        if elegida == Self.otraColeccion { nuevaColeccion = "" } else { mover(a: elegida) }
                    }))
            }
            if let nuevaColeccion {
                HStack(spacing: Estilo.espacioControl) {
                    CampoTextoBrida(TextosZona02d.t("favoritos.nombre-coleccion"), texto: Binding(
                        get: { nuevaColeccion }, set: { self.nuevaColeccion = $0 }))
                        .frame(maxWidth: 280)
                        .onSubmit { mover(a: nuevaColeccion) }
                    Button(TextosZona02e.t("x.coleccion.mover")) { mover(a: nuevaColeccion) }
                        .buttonStyle(.bridaPrimario)
                        .disabled(ocupada || nuevaColeccion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(TextosZona02d.t("comun.cancelar")) { self.nuevaColeccion = nil }
                        .buttonStyle(.bridaSecundario)
                }
            }
            if let falloColeccion {
                Text(falloColeccion).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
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
                        .buttonStyle(.bridaPrimario)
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
            ForEach(Array(entidad.evidencia.prefix(1).enumerated()), id: \.offset) { _, evidencia in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(TextosBrida.texto("x.ficha.evidencia", respaldo: "«%@»", causa: evidencia.texto))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    if let url = Self.urlSegura(evidencia.url) {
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
                }
            }
            if entidad.comprobada, entidad.tipo != .tecnica {
                DesplegableBrida(TextosZona02e.t("x.ficha.datos-fuente")) { datosDeLaFuente(entidad) }
            }
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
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
