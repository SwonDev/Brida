//
//  VistaEnlacesX.swift — los repositorios, modelos, artículos y páginas de lo guardado de X
//
//  Junta los enlaces de las publicaciones que deja ver el filtro. Cada uno sale una vez, con cuántas lo mencionan, y
//  lleva a la publicación o a su página. Abrirlo es siempre un clic.
//

import GestorModelosCore
import SwiftUI

struct VistaEnlacesX: View {
    let modelo: ModeloX
    let descubridor: DescubridorX
    let alVer: (UUID) -> Void
    @State private var recursos: [RecursoX]?
    /// La clase que se enseña sola; `nil`, todas.
    @State private var clase: RecursoX.Clase?
    /// El recurso que enseña quién lo menciona.
    @State private var abierto: String?
    @State private var encima: String?
    @FocusState private var foco: String?
    @State private var filaActiva: String?
    @Environment(\.desplazadorFocoFilas) private var desplazador

    private struct Clave: Equatable { let ids: [UUID]; let elementos: [ElementoX]; let hallazgos: [DescubiertoX.Hallazgo] }

    var body: some View {
        Group {
            if let recursos {
                if recursos.isEmpty {
                    EstadoSinDatos(titulo: TextosZona02e.t("x.recursos.vacio"), causa: TextosZona02e.t("x.recursos.vacio-causa"), esError: false)
                        .centrado()
                } else {
                    lista(recursos)
                }
            } else {
                EstadoCargando(seccion: TextosZona02e.t("x.enlaces.cargando"))
            }
        }
        .task(id: Clave(ids: modelo.filtrados.map(\.id), elementos: modelo.elementos, hallazgos: hallazgos)) {
            recursos = await Self.juntar(modelo.filtrados, hallazgos)
        }
    }

    /// Lo guardado en Descubrir no tiene categoría, autor ni nota: solo lo acota lo que se busca.
    private var hallazgos: [DescubiertoX.Hallazgo] {
        guard modelo.filtros.vacio else { return [] }
        let guardados = descubridor.novedades?.hallazgos.filter(\.guardado) ?? []
        let busca = TextoAjenoX.clave(modelo.consulta)
        return busca.isEmpty ? guardados : guardados.filter {
            TextoAjenoX.clave([$0.titulo, $0.descripcion ?? "", $0.interes, $0.enlace.absoluteString].joined(separator: " ")).contains(busca)
        }
    }

    @concurrent
    private nonisolated static func juntar(_ elementos: [ElementoX], _ hallazgos: [DescubiertoX.Hallazgo]) async -> [RecursoX] {
        RecursoX.de(elementos, y: hallazgos)
    }

    private enum Renglon {
        case clase(RecursoX.Clase, Int)
        case recurso(RecursoX)

        var id: String {
            switch self {
            case let .clase(clase, _): "clase-\(clase.rawValue)"
            case let .recurso(recurso): recurso.id
            }
        }
    }

    private func lista(_ recursos: [RecursoX]) -> some View {
        let porClase = Dictionary(grouping: recursos, by: \.clase)
        // Si el filtro de la barra deja sin nada a la clase elegida, se enseñan todas.
        let elegida = clase.flatMap { porClase[$0] == nil ? nil : $0 }
        let renglones = RecursoX.Clase.allCases.filter { elegida == nil || $0 == elegida }.flatMap { clase in
            porClase[clase].map { [Renglon.clase(clase, $0.count)] + $0.map(Renglon.recurso) } ?? []
        }
        let orden = renglones.compactMap { renglon in if case let .recurso(recurso) = renglon { recurso.id } else { nil } }
        return VStack(alignment: .leading, spacing: 0) {
            if porClase.count > 1 {
                SelectorBrida(
                    opciones: [(valor: RecursoX.Clase?.none, titulo: TextosZona02d.t("x.filtro.todos"))]
                        + RecursoX.Clase.allCases.filter { porClase[$0] != nil }.map { (valor: .some($0), titulo: Self.titulo($0)) },
                    seleccion: Binding(get: { elegida }, set: { clase = $0 }),
                    etiquetaAccesible: TextosZona02e.t("x.recursos.clase"))
            }
            FilasRecicladas(renglones, id: \.id, altoEstimado: 68) { renglon, _ in
                switch renglon {
                case let .clase(clase, recuento): cabecera(clase, recuento)
                case let .recurso(recurso): fila(recurso, orden)
                }
            }
        }
        .frame(maxWidth: MedidasListaX.ancho, alignment: .leading)
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lista-enlaces-x")
    }

    private func cabecera(_ clase: RecursoX.Clase, _ recuento: Int) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(Self.titulo(clase)).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Text(FormatoNumeros.entero(recuento))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
            }
            .padding(.horizontal, Estilo.espacioControl)
            ReglaBrida()
        }
        .padding(.top, Estilo.espacioSeccion)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    static func titulo(_ clase: RecursoX.Clase) -> String { TextosZona02e.t("x.recursos.\(clase.rawValue)") }

    /// La fila despliega quién lo menciona; «Abrir» va a su página.
    private func fila(_ recurso: RecursoX, _ orden: [String]) -> some View {
        let desplegado = abierto == recurso.id
        let anchoAbrir: CGFloat = 88
        return VStack(alignment: .leading, spacing: 0) {
            Button { alternar(recurso.id) } label: {
                HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(verbatim: recurso.nombre).font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto)
                            .lineLimit(1).truncationMode(.middle)
                        if let descripcion = recurso.descripcion {
                            Text(verbatim: descripcion).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(1)
                        }
                        Text(detalle(recurso)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit().lineLimit(1)
                    }
                    Spacer(minLength: Estilo.espacioControl)
                    // El botón vive en la capa de la fila, fuera de esta etiqueta.
                    Color.clear.frame(width: anchoAbrir, height: Estilo.altoControl)
                }
                .padding(.vertical, Estilo.espacioGrupo)
                .padding(.horizontal, Estilo.espacioControl)
                .fondoDeFila(desplegado || encima == recurso.id)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { dentro in if dentro { encima = recurso.id } else if encima == recurso.id { encima = nil } }
            .modifier(FocoBotonFilaBrida(foco: $foco, fila: recurso.id, abrir: { alternar(recurso.id) }, volver: { abierto = nil }, mover: { direccion in
                let indices = Dictionary(orden.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { una, _ in una })
                return NavegacionFilasBrida.mover(direccion, desde: foco ?? filaActiva, ids: orden, indicesPorID: indices, columnas: 1,
                                                  foco: $foco, activa: &filaActiva, desplazador: desplazador)
            }))
            .overlay(alignment: .trailing) {
                Button(TextosZona02d.t("comun.abrir")) { modelo.abrirEnlace(recurso.url) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02e.t("x.ficha.abrir-direccion", recurso.url.absoluteString))
                    .padding(.trailing, Estilo.espacioControl)
            }
            .menuContextualBrida([
                AccionMenuBrida(titulo: TextosZona02d.t("comun.abrir")) { modelo.abrirEnlace(recurso.url) },
                AccionMenuBrida(titulo: TextosZona02e.t("x.recursos.copiar")) {
                    modelo.copiar(recurso.url.absoluteString, dicho: TextosZona02e.t("x.recursos.copiado"))
                },
            ])
            .anilloFocoFilaBrida(id: recurso.id, foco: $foco)
            .accessibilityValue(TextosZona02d.t(desplegado ? "filtros.abierto" : "filtros.cerrado"))
            if desplegado { menciones(recurso) }
            ReglaBrida()
        }
        .accessibilityElement(children: .contain)
    }

    private func alternar(_ id: String) { abierto = abierto == id ? nil : id }

    private func menciones(_ recurso: RecursoX) -> some View {
        let ids = Set(recurso.publicaciones)
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if let hallazgo = descubridor.novedades?.hallazgos.first(where: { $0.id == recurso.hallazgo }) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    Text(TextosZona02e.t("x.recursos.de-descubrir")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    Spacer(minLength: Estilo.espacioControl)
                    Button(TextosZona02d.t("comun.quitar")) { Task { _ = await descubridor.soltar(hallazgo) } }.buttonStyle(.bridaSecundario)
                }
            }
            ForEach(modelo.elementos.filter { ids.contains($0.id) }) { elemento in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(verbatim: VistaXGuardados.titular(elemento)).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).lineLimit(2)
                        Text(VistaXGuardados.procedencia(elemento)).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    Spacer(minLength: Estilo.espacioControl)
                    Button(TextosZona02e.t("x.recursos.ver")) { alVer(elemento.id) }.buttonStyle(.bridaSecundario)
                }
            }
        }
        .padding(.horizontal, Estilo.espacioTarjeta)
        .padding(.bottom, Estilo.espacioGrupo)
    }

    private func detalle(_ recurso: RecursoX) -> String {
        let cuantas = recurso.publicaciones.isEmpty ? TextosZona02e.t("x.recursos.de-descubrir") : FormatoNumeros.plural(recurso.publicaciones.count, TextosZona02e.t("x.recursos.publicacion"), TextosZona02e.t("x.recursos.publicaciones"))
        let quien = recurso.publicaciones.first.flatMap { id in modelo.elementos.first { $0.id == id } }.map { elemento in
            VistaXGuardados.titular(elemento)
        }
        // Con su propia descripción ya se sabe de qué va: quién lo cuenta sale al desplegarla.
        return [recurso.estrellas.map { ModeloX.cuantas("x.ficha.estrellas", $0) }, recurso.lenguaje, recurso.licencia, cuantas,
                recurso.descripcion == nil ? quien : nil].compactMap(\.self).joined(separator: " · ")
    }
}
