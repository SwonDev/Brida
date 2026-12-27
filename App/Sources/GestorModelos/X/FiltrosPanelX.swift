//
//  FiltrosPanelX.swift — por qué se puede filtrar lo guardado de X: cada opción se marca y se desmarca, y se suman
//

import GestorModelosCore
import SwiftUI

struct FiltrosPanelX: View {
    let modelo: ModeloX
    @State private var buscado = ""
    @State private var etiquetaBuscada = ""

    private static let frecuentes = 8

    var body: some View {
        bloque(TextosZona02e.t("x.categoria")) {
            ForEach(modelo.categorias.filter { modelo.cuenta($0.id) > 0 || modelo.filtros.categorias.contains($0.id) }) { categoria in
                opcion(categoria.titulo, modelo.cuenta(categoria.id), \.categorias, categoria.id)
            }
            FiltroOpcionBrida(titulo: TextosZona02e.t("x.categoria.sin"), recuento: modelo.recuentos.sinCategoria, elegida: modelo.filtros.sinCategoria) {
                modelo.filtros.sinCategoria.toggle()
            }
        }
        if !modelo.recuentos.etiquetas.isEmpty { etiquetas }
        bloque(TextosZona02e.t("x.contenido")) {
            ForEach(ContenidoX.allCases.filter { modelo.recuentos.contenido[$0] != nil }, id: \.self) { cosa in
                opcion(cosa.titulo, modelo.recuentos.contenido[cosa] ?? 0, \.contenido, cosa)
            }
        }
        bloque(TextosZona02e.t("x.plazo")) {
            // Una sola a la vez: un menú, no casillas.
            MenuBrida(TextosZona02e.t("x.plazo"), opciones: [(PlazoX?.none, TextosZona02e.t("x.plazo.cualquiera"))] + PlazoX.allCases.map { (.some($0), $0.titulo) },
                      seleccion: Bindable(modelo).filtros.plazo, mostrarEtiqueta: false, ajustaAlAncho: true)
        }
        autores
        bloque(TextosZona02e.t("x.tema")) {
            ForEach(modelo.temas, id: \.tema) { tema, recuento in opcion(tema.titulo, recuento, \.temas, tema) }
        }
        // Con una sola colección no hay nada que separar.
        if modelo.colecciones.count > 1 {
            bloque(TextosZona02d.t("comun.coleccion")) {
                ForEach(modelo.colecciones) { opcion($0.titulo, $0.recuento, \.colecciones, $0.nombre) }
            }
        }
        if modelo.recuentos.fueraDeX > 0 || modelo.filtros.soloFueraDeX {
            bloque("X") {
                FiltroOpcionBrida(titulo: TextosZona02e.t("x.fuera"), recuento: modelo.recuentos.fueraDeX, elegida: modelo.filtros.soloFueraDeX) {
                    modelo.filtros.soloFueraDeX.toggle()
                }
            }
        }
        bloque(TextosZona02d.t("x.investigacion")) {
            ForEach(ModeloX.FiltroInvestigacionX.allCases.filter { $0 != .sinMarcador && modelo.cuentaInvestigacion($0) > 0 }, id: \.self) { filtro in
                opcion(filtro.titulo, modelo.cuentaInvestigacion(filtro), \.investigacion, filtro)
            }
        }
    }

    /// Las más usadas y las elegidas; las demás, escribiendo parte de su nombre.
    private var etiquetas: some View {
        let clave = TextoAjenoX.clave(etiquetaBuscada.replacing("#", with: ""))
        let casan = modelo.recuentos.etiquetas.filter { clave.isEmpty || TextoAjenoX.clave($0.nombre).contains(clave) }.prefix(Self.frecuentes)
        let elegidas = modelo.recuentos.etiquetas.filter { etiqueta in
            modelo.filtros.etiquetas.contains(etiqueta.nombre) && !casan.contains { $0.nombre == etiqueta.nombre }
        }
        return bloque(TextosZona02e.t("x.etiquetas")) {
            if modelo.recuentos.etiquetas.count > Self.frecuentes {
                CampoTextoBrida(TextosZona02e.t("x.etiquetas.buscar"), texto: $etiquetaBuscada).padding(.bottom, Estilo.espacioMicro)
            }
            ForEach(elegidas + casan, id: \.nombre) { opcion("#\($0.nombre)", $0.recuento, \.etiquetas, $0.nombre) }
        }
    }

    /// Quienes más aparecen; los demás, escribiendo parte de su nombre.
    private var autores: some View {
        bloque(TextosZona02d.t("x.autor")) {
            if modelo.autores.count > Self.frecuentes {
                CampoTextoBrida(TextosZona02e.t("x.autor.buscar"), texto: $buscado).padding(.bottom, Estilo.espacioMicro)
            }
            ForEach(Self.autores(modelo.autores, buscado: buscado, elegidos: modelo.filtros.autores)) { autor in
                opcion(ModeloX.autor(autor.usuario), autor.recuento, \.autores, autor.usuario)
            }
        }
    }

    static func autores(_ todos: [ModeloX.Autor], buscado: String, elegidos: Set<String>) -> [ModeloX.Autor] {
        let texto = buscado.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        let casan = texto.isEmpty ? todos : todos.filter { $0.usuario.localizedStandardContains(texto) }
        let primeros = casan.sorted { ($1.recuento, $0.usuario) < ($0.recuento, $1.usuario) }.prefix(frecuentes)
        return todos.filter { autor in elegidos.contains(autor.usuario) && !primeros.contains(autor) } + primeros
    }

    private func bloque(_ titulo: String, @ViewBuilder _ opciones: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            EtiquetaBrida(titulo).padding(.bottom, Estilo.espacioMicro)
            opciones()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Estilo.espacioTarjeta)
    }

    private func opcion<Valor: Hashable>(_ titulo: String, _ recuento: Int, _ clase: WritableKeyPath<FiltrosX, Set<Valor>>, _ valor: Valor) -> some View {
        FiltroOpcionBrida(titulo: titulo, recuento: recuento, elegida: modelo.filtros[keyPath: clase].contains(valor)) {
            modelo.filtros[keyPath: clase].formSymmetricDifference([valor])
        }
    }
}

extension ModeloX.FiltroInvestigacionX {
    var titulo: String { estado.map(PresentacionMarcadorX.etiquetaInvestigacion) ?? PresentacionMarcadorX.sinMarcador }
}
