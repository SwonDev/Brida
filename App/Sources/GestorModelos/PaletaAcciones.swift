//
//  PaletaAcciones.swift — catálogo y búsqueda de la paleta ⌘K
//
//  Una sola fuente para las cuatro familias que pide la paleta: secciones,
//  modelos, generaciones y acciones. Reutiliza `Seccion.todas`, el inventario
//  del `AlmacenApp`, las generaciones del contexto de fichas, `CatalogoAtajos`
//  y el normalizador de `IndiceAjustes`; no crea un segundo catálogo de
//  secciones ni un índice paralelo de modelos.
//
//  La búsqueda es local e inmediata: ninguna tecla consulta el backend. La
//  búsqueda por significado existente se ofrece como acción explícita, no como
//  una segunda lista de resultados.
//

import AppKit
import BarraBrida
import GestorModelosCore
import SwiftUI

/// Familia de una fila.
enum FamiliaPaleta: Int, CaseIterable, Sendable {
    case accion = 0
    case seccion = 1
    case modelo = 2
    case generacion = 3
    case conversacion = 4
    case guardadoX = 5

    var titulo: String {
        switch self {
        case .accion: TextosZona02b.texto("zona02b.paletaaccionesswift.001")
        case .seccion: TextosZona02b.texto("zona02b.paletaaccionesswift.002")
        case .modelo: TextosZona02b.texto("zona02b.paletaaccionesswift.003")
        case .generacion: TextosZona02b.texto("zona02b.paletaaccionesswift.004")
        case .conversacion: TextosZona02b.texto("zona02b.paleta.conversaciones")
        case .guardadoX: TextosZona02b.texto("zona02b.paleta.guardados-x")
        }
    }

    /// Qué es una sola fila.
    var singular: String {
        switch self {
        case .accion: TextosZona02b.texto("zona02b.paleta.es-accion")
        case .seccion: TextosZona02b.texto("zona02b.paleta.es-seccion")
        case .modelo: TextosZona02b.texto("zona02b.paleta.es-modelo")
        case .generacion: TextosZona02b.texto("zona02b.paleta.es-creacion")
        case .conversacion: TextosZona02b.texto("zona02b.paleta.es-conversacion")
        case .guardadoX: TextosZona02b.texto("zona02b.paleta.es-guardado-x")
        }
    }
}

/// Qué hace una fila al elegirla. Las entidades abren su ficha 360; las
/// secciones navegan; las acciones ejecutan un comando real y acotado.
enum DestinoPaleta: Hashable {
    case seccion(String)
    case ficha(IdFichaUniversal)
    case accion(AccionPaleta)
}

/// Acciones que no son «ir a una sección». Se ejecutan desde la paleta y
/// reutilizan los mismos caminos que el menú (⌘0, vista, tema) o la búsqueda
/// semántica ya existente.
enum AccionPaleta: Hashable {
    case alternarNavegacion
    case vista(ModoVistaCivitai)
    case tema(BaseEstilo)
    case buscarSignificado(String)
    /// El id con el que el servicio conoce al modelo.
    case trabajarCon(modelo: String)
    case sesionTrabajar(UUID)
    case conversacion(UUID)
    case guardadoX(UUID)
    /// Abre el panel de la barra de menús en esa utilidad.
    case utilidad(IdUtilidadBarra)
    case preguntar(String)
}

/// Lo que se ve a la izquierda de una fila: lo real si lo hay (el logo, la imagen, los colores del estilo) y, si no, el
/// icono con el color de su familia.
enum VisualPaleta: Hashable {
    case icono(IconoBrida, FamiliaColor)
    case modelo(id: String, nombre: String)
    case miniatura(ruta: String)
    case estilo(BaseEstilo)
    case utilidad(IdUtilidadBarra)
}

struct EntradaPaleta: Identifiable, Hashable {
    let id: String
    let familia: FamiliaPaleta
    let titulo: String
    let detalle: String?
    let visual: VisualPaleta
    /// Cómo está ahora («Cargado»), con su punto de color.
    let estado: String?
    let atajo: String?
    let destino: DestinoPaleta
    /// Palabras que no se pintan pero sí se buscan (id, grupo, motor, prompt).
    let terminos: [String]

    init(id: String, familia: FamiliaPaleta, titulo: String, detalle: String? = nil,
         visual: VisualPaleta, estado: String? = nil, atajo: String? = nil, destino: DestinoPaleta,
         terminos: [String] = []) {
        self.id = id
        self.familia = familia
        self.titulo = titulo
        self.detalle = detalle
        self.visual = visual
        self.estado = estado
        self.atajo = atajo
        self.destino = destino
        self.terminos = terminos
    }
}

/// Lo que hace la paleta con una tecla. Vive aquí, separado del monitor de `NSEvent`, para poder probarlo: ↑ y ↓ mueven,
/// ⌘↩ y ⌥↩ hacen lo segundo y lo tercero de la fila, Escape cierra, y ninguna otra tecla se roba al campo.
enum AccionTeclaPaleta: Equatable, Sendable {
    case mover(Int)
    /// Posición de la acción en el pie: 1 para ⌘↩, 2 para ⌥↩. La primera es Retorno, que envía el campo.
    case accion(Int)
    case cerrar

    /// Códigos de tecla de macOS: 126 ↑, 125 ↓, 53 Esc, 36 Retorno y 76 Intro.
    static func de(codigo: UInt16, modificadores: NSEvent.ModifierFlags = []) -> AccionTeclaPaleta? {
        let pulsados = modificadores.intersection([.command, .option, .control, .shift])
        switch (codigo, pulsados) {
        case (126, []): return .mover(-1)
        case (125, []): return .mover(1)
        case (53, []): return .cerrar
        case (36, .command), (76, .command): return .accion(1)
        case (36, .option), (76, .option): return .accion(2)
        // Los atajos de edición del campo (⌘←, ⌥→, ⌃A…) siguen funcionando.
        default: return nil
        }
    }
}

/// Lo último que la persona abrió desde la paleta: secciones y modelos, el más reciente primero.
enum RecientesPaleta {
    static let maximo = 4
    private static let clave = "paleta.recientes"

    static func leer(_ defaults: UserDefaults) -> [String] { defaults.stringArray(forKey: clave) ?? [] }

    static func anotar(_ entrada: EntradaPaleta, en defaults: UserDefaults) {
        guard entrada.familia == .seccion || entrada.familia == .modelo else { return }
        let ids = [entrada.id] + leer(defaults).filter { $0 != entrada.id }
        defaults.set(Array(ids.prefix(maximo)), forKey: clave)
    }
}

enum CatalogoPaleta {
    /// Construye el catálogo completo con los datos ya cargados por la app.
    /// `atajo` da la combinación vigente de un comando; `cargado`, si un modelo está en la memoria.
    static func entradas(secciones: [Seccion] = Seccion.todas,
                         modelos: [FilaModelo] = [],
                         generaciones: [ElementoGaleria] = [],
                         temas: [BaseEstilo] = BaseEstilo.allCases,
                         atajo: (String) -> String? = { _ in nil },
                         cargado: (FilaModelo) -> Bool = { _ in false }) -> [EntradaPaleta] {
        var resultado: [EntradaPaleta] = []
        resultado.append(contentsOf: acciones(temas: temas, atajo: atajo))
        resultado.append(contentsOf: destinos(secciones: secciones, modelos: modelos, atajo: atajo, cargado: cargado))
        resultado.append(contentsOf: generaciones.map(filaGeneracion))
        return resultado
    }

    /// Adónde se puede ir sin escribir nada.
    static func destinos(secciones: [Seccion] = Seccion.todas, modelos: [FilaModelo], atajo: (String) -> String? = { _ in nil },
                         cargado: (FilaModelo) -> Bool = { _ in false }) -> [EntradaPaleta] {
        secciones.map { filaSeccion($0, atajo: atajo("ver.seccion.\($0.id)")) } + modelos.map { filaModelo($0, cargado: cargado($0)) }
    }

    private static func esDestino(_ entrada: EntradaPaleta) -> Bool { entrada.familia == .seccion || entrada.familia == .modelo }

    static func acciones(temas: [BaseEstilo] = BaseEstilo.allCases,
                         atajo: (String) -> String? = { _ in nil }) -> [EntradaPaleta] {
        var acciones: [EntradaPaleta] = [
            EntradaPaleta(
                id: "accion:navegacion", familia: .accion,
                titulo: TextosZona02b.texto("zona02b.paletaaccionesswift.005"), detalle: TextosZona02b.texto("zona02b.paletaaccionesswift.006"),
                visual: .icono(.plegarNavegacion, .accion), atajo: atajo("ver.alternar-navegacion"),
                destino: .accion(.alternarNavegacion),
                terminos: [TextosZona02b.texto("zona02b.paletaaccionesswift.007"), "sidebar", "plegar"]),
            EntradaPaleta(
                id: "accion:vista-rejilla", familia: .accion,
                titulo: TextosZona02b.texto("zona02b.paletaaccionesswift.008"), detalle: TextosZona02b.texto("zona02b.paletaaccionesswift.009"),
                visual: .icono(.vistaRejilla, .accion),
                destino: .accion(.vista(.rejilla)),
                terminos: [TextosZona02b.texto("zona02b.paletaaccionesswift.010"), TextosZona02b.texto("zona02b.paletaaccionesswift.011")]),
            EntradaPaleta(
                id: "accion:vista-lista", familia: .accion,
                titulo: TextosZona02b.texto("zona02b.paletaaccionesswift.012"), detalle: TextosZona02b.texto("zona02b.paletaaccionesswift.009"),
                visual: .icono(.vistaLista, .accion),
                destino: .accion(.vista(.lista)),
                terminos: [TextosZona02b.texto("zona02b.paletaaccionesswift.013"), TextosZona02b.texto("zona02b.paletaaccionesswift.011")]),
        ]
        acciones.append(contentsOf: temas.map { tema in
            EntradaPaleta(
                id: "accion:tema-\(tema.rawValue)", familia: .accion,
                titulo: TextosZona02b.texto("zona02b.paletaaccionesswift.014", [String(describing: (tema.titulo))]),
                detalle: tema.tema.descripcion,
                visual: .estilo(tema),
                destino: .accion(.tema(tema)),
                terminos: ["color", "acento", "tema", "estilo", "style", "theme", "样式"])
        })
        return acciones
    }

    /// «Trabajar con …» por cada modelo de chat, y las sesiones: las abiertas y las de antes, por su nombre.
    static func trabajar(modelos: [(id: String, nombre: String)], sesiones: [(id: UUID, titulo: String, carpeta: String)]) -> [EntradaPaleta] {
        modelos.map { modelo in
            EntradaPaleta(id: "trabajar:modelo:\(modelo.id)", familia: .accion, titulo: TextosZona02c.t("trabajar.paleta.con", modelo.nombre),
                          detalle: TextosZona02c.t("trabajar.paleta.con.detalle"), visual: .icono(.trabajar, .crear),
                          destino: .accion(.trabajarCon(modelo: modelo.id)), terminos: [modelo.id, "omp"])
        } + sesiones.map { sesion in
            EntradaPaleta(id: "trabajar:sesion:\(sesion.id.uuidString)", familia: .accion, titulo: TextosZona02c.t("trabajar.paleta.sesion", sesion.titulo),
                          detalle: sesion.carpeta, visual: .icono(.trabajar, .crear), destino: .accion(.sesionTrabajar(sesion.id)), terminos: ["omp"])
        }
    }

    /// Las conversaciones del Asistente, por su título.
    static func conversaciones(_ conversaciones: [ConversacionVLM]) -> [EntradaPaleta] {
        conversaciones.map { conversacion in
            EntradaPaleta(id: "conversacion:\(conversacion.id.uuidString)", familia: .conversacion, titulo: conversacion.titulo,
                          detalle: FormatoNumeros.fechaAbreviada(conversacion.actualizada), visual: .icono(.asistente, .crear),
                          destino: .accion(.conversacion(conversacion.id)))
        }
    }

    /// Lo guardado de X: por su texto, su resumen, quién lo escribió, sus etiquetas y los proyectos que nombra.
    static func guardadosX(_ elementos: [ElementoX]) -> [EntradaPaleta] {
        elementos.map { elemento in
            let escrito = elemento.publicaciones.map(\.texto).joined(separator: " ")
            let resumen = elemento.marcador?.resumen
            let titulo = [resumen, escrito].compactMap(\.self).first { !$0.isEmpty } ?? elemento.raiz.urlCanonica
            return EntradaPaleta(
                id: "guardado-x:\(elemento.id.uuidString)", familia: .guardadoX,
                titulo: String(titulo.replacing(/\s+/, with: " ").prefix(120)), detalle: ModeloX.autor(elemento.raiz.usuario),
                visual: .icono(.guardadosX, .buscar), destino: .accion(.guardadoX(elemento.id)),
                terminos: [String(escrito.prefix(600)), elemento.marcador?.nota ?? ""] + (elemento.marcador?.etiquetas ?? [])
                    + (elemento.marcador?.entidades ?? []).map(\.nombre))
        }
    }

    /// Las utilidades de la barra de menús. Salen al buscarlas, por su nombre o por otras palabras con las que se las llama.
    static func utilidades() -> [EntradaPaleta] {
        IdUtilidadBarra.allCases.map { utilidad in
            EntradaPaleta(
                id: "accion:utilidad-\(utilidad.rawValue)", familia: .accion,
                titulo: utilidad.nombre, detalle: TextosZona02c.t("utilidades-barra.paleta"),
                visual: .utilidad(utilidad), destino: .accion(.utilidad(utilidad)), terminos: utilidad.palabras)
        }
    }

    /// Una fila por sección. El número y el atajo salen de `Seccion`; agrupar
    /// en la barra lateral no los renombra ni los renumera.
    static func filaSeccion(_ seccion: Seccion, atajo: String? = nil) -> EntradaPaleta {
        EntradaPaleta(
            id: "seccion:\(seccion.id)",
            familia: .seccion,
            titulo: seccion.titulo,
            detalle: TextosZona02b.texto("zona02b.paleta.seccion.\(seccion.id)"),
            visual: .icono(IconoBrida.seccion(seccion.id), seccion.grupo.familia),
            atajo: atajo,
            destino: .seccion(seccion.id),
            terminos: [seccion.id, seccion.grupo.rawValue])
    }

    static func filaModelo(_ fila: FilaModelo, cargado: Bool = false) -> EntradaPaleta {
        let modalidad = fila.modalidades.first.map { PresentacionModalidad.titulo($0) }
        let motor = PresentacionEvento.motorPresentado(fila.modelo.motor ?? fila.modelo.motorElegido)
        // El motor es lo que distingue dos filas del mismo modelo; la modalidad
        // ya la dice la ficha y el icono. Un dato, un sitio.
        return EntradaPaleta(
            id: "modelo:\(fila.id)",
            familia: .modelo,
            titulo: fila.modelo.nombreVisible,
            detalle: motor ?? modalidad,
            visual: .modelo(id: fila.modelo.idBackend, nombre: fila.modelo.nombreVisible),
            estado: cargado ? TextosZona02b.texto("zona02b.paleta.cargado") : nil,
            destino: .ficha(IdFichaUniversal(tipo: .modelo, referencia: fila.id,
                                             titulo: fila.modelo.nombreVisible)),
            terminos: [fila.id] + [modalidad, motor].compactMap(\.self))
    }

    static func filaGeneracion(_ elemento: ElementoGaleria) -> EntradaPaleta {
        let prompt = elemento.textos?.prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Sin prompt, la fecha distingue dos generaciones del mismo tipo:
        // dos filas idénticas no se pueden elegir por su nombre.
        let titulo = prompt.flatMap { $0.isEmpty ? nil : String($0.prefix(72)) }
            ?? "\(elemento.etiquetaTipo) · \(elemento.fechaTexto)"
        let tipo = PestanaGaleria.deTipoDeReferencia(elemento.tipo)?.titulo ?? PalabrasServicio.texto(elemento.tipo)
        let detalle = [tipo, elemento.estado.map { PalabrasServicio.texto($0) }].compactMap { $0 }.joined(separator: " · ")
        var terminos = [elemento.jobId, elemento.tipo, detalle]
        if let modelo = elemento.modelo?.id { terminos.append(modelo) }
        terminos.append(contentsOf: elemento.loras.compactMap(\.nombre))
        return EntradaPaleta(
            id: "generacion:\(elemento.jobId)",
            familia: .generacion,
            titulo: titulo,
            detalle: detalle,
            visual: elemento.miniatura?.ruta.map { .miniatura(ruta: $0) } ?? .icono(.galeriaGeneraciones, .crear),
            destino: .ficha(IdFichaUniversal(
                tipo: .generacion, referencia: elemento.jobId, titulo: titulo,
                pestanaGaleria: PestanaGaleria.deTipoDeReferencia(elemento.tipo)?.rawValue)),
            terminos: terminos)
    }

    /// Filtro local: todos los tokens deben empezar una palabra. Puntúa antes
    /// el título que el detalle, y a igualdad respeta familia y orden.
    static func filtrar(_ consulta: String, en entradas: [EntradaPaleta],
                        limite: Int = 40) -> [EntradaPaleta] {
        filtrar(consulta, en: entradas.map { EntradaBuscable($0) }, limite: limite)
    }

    static func filtrar(_ consulta: String, en entradas: [EntradaBuscable],
                        limite: Int = 40) -> [EntradaPaleta] {
        let normalizada = IndiceAjustes.normalizar(consulta)
        guard !normalizada.isEmpty else { return entradas.map(\.entrada).filter(esDestino) }
        let tokens = normalizada.split(separator: " ").map(String.init)
        var puntuadas: [(entrada: EntradaPaleta, puntos: Int, orden: Int)] = []
        for (orden, buscable) in entradas.enumerated() {
            guard tokens.allSatisfy({ token in buscable.texto.palabras.contains { $0.hasPrefix(token) } }) else { continue }
            let puntos: Int
            if buscable.texto.titulo == normalizada {
                puntos = 0
            } else if buscable.texto.titulo.hasPrefix(normalizada) {
                puntos = 1
            } else if buscable.texto.titulo.split(separator: " ").contains(where: { $0.hasPrefix(tokens[0]) }) {
                puntos = 2
            } else if buscable.texto.detalle.split(separator: " ").contains(where: { $0.hasPrefix(tokens[0]) }) {
                puntos = 3
            } else {
                puntos = 4
            }
            puntuadas.append((buscable.entrada, puntos, orden))
        }
        let elegidas = puntuadas.sorted {
            $0.puntos != $1.puntos ? $0.puntos < $1.puntos : $0.orden < $1.orden
        }.map(\.entrada)
        // Cargar un modelo ya está en el pie de su fila: la orden suelta solo sale si se busca por el verbo.
        let modelos = Set(elegidas.filter { $0.familia == .modelo }.map { $0.id.dropFirst("modelo:".count) })
        return Array(elegidas.filter { entrada in
            guard entrada.id.hasPrefix(prefijoComandoModelo) else { return true }
            return !modelos.contains { entrada.id.hasPrefix("\(prefijoComandoModelo)\($0):") }
        }.prefix(max(0, limite)))
    }

    static let prefijoComandoModelo = "accion-modelo:"

    /// Lo que se puede hacer con el texto tal cual, se haya encontrado algo o no.
    static func conLoEscrito(_ consulta: String) -> [EntradaPaleta] {
        let texto = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty else { return [] }
        return [
            EntradaPaleta(id: "escrito:preguntar", familia: .accion,
                          titulo: TextosZona02b.texto("zona02b.paleta.preguntar-al-asistente", [texto]),
                          visual: .icono(.asistente, .crear), destino: .accion(.preguntar(texto))),
            EntradaPaleta(id: "escrito:significado", familia: .accion,
                          titulo: TextosZona02b.texto("zona02b.panelbusquedavistaswift.020", [texto]),
                          visual: .icono(.semantica, .buscar), destino: .accion(.buscarSignificado(texto))),
        ]
    }

    /// Los grupos que se pintan, en orden. Sin consulta: lo último que se abrió, las secciones y los modelos.
    /// Con consulta manda la familia del mejor resultado, así que la primera fila es la que abre Retorno.
    static func grupos(_ filtradas: [EntradaPaleta], recientes: [String], hayConsulta: Bool) -> [[EntradaPaleta]] {
        let deReciente = hayConsulta ? [] : recientes.compactMap { id in filtradas.first { $0.id == id } }
        let vistas = Set(deReciente.map(\.id))
        var familias: [FamiliaPaleta] = [], porFamilia: [FamiliaPaleta: [EntradaPaleta]] = [:]
        for entrada in filtradas where !vistas.contains(entrada.id) {
            if porFamilia[entrada.familia] == nil { familias.append(entrada.familia) }
            porFamilia[entrada.familia, default: []].append(entrada)
        }
        return ([deReciente] + familias.compactMap { porFamilia[$0] }).filter { !$0.isEmpty }
    }
}

/// Lo que se compara de una entrada, ya sin tildes ni mayúsculas. No toca nada de la pantalla: puede prepararse aparte.
nonisolated struct TextoBuscable: Sendable {
    let titulo: String
    let detalle: String
    let palabras: [String]

    typealias Crudo = (titulo: String, detalle: String, terminos: [String])

    init(_ crudo: Crudo) {
        titulo = IndiceAjustes.normalizar(crudo.titulo)
        detalle = IndiceAjustes.normalizar(crudo.detalle)
        palabras = titulo.split(separator: " ").map(String.init) + detalle.split(separator: " ").map(String.init)
            + crudo.terminos.flatMap { IndiceAjustes.normalizar($0).split(separator: " ").map(String.init) }
    }

    @concurrent static func aparte(_ crudos: [Crudo]) async -> [TextoBuscable] { crudos.map(TextoBuscable.init) }
}

/// Una entrada con su texto ya preparado para comparar. Se prepara una vez, no con cada letra que se escribe.
struct EntradaBuscable {
    let entrada: EntradaPaleta
    let texto: TextoBuscable

    init(_ entrada: EntradaPaleta, texto: TextoBuscable) {
        self.entrada = entrada
        self.texto = texto
    }

    init(_ entrada: EntradaPaleta) {
        self.init(entrada, texto: TextoBuscable(entrada.crudo))
    }
}

extension EntradaPaleta {
    fileprivate var crudo: TextoBuscable.Crudo { (titulo, detalle ?? "", terminos) }
}

/// Lo que se puede encontrar en la paleta. Sin nada escrito solo hacen falta las secciones y los modelos, tal cual; el
/// resto, con su texto preparado para buscar, se deja listo aparte en cuanto la paleta se ve, y así la primera letra
/// tampoco espera.
@MainActor
final class CatalogoVivoPaleta<Clave: Equatable> {
    private var claveDestinos: Clave?
    private var destinos: [EntradaPaleta] = []
    private var claveBuscables: Clave?
    private var buscables: [EntradaBuscable] = []
    private var preparando: Task<Void, Never>?
    /// Veces que se ha preparado en el hilo principal porque alguien escribió antes de que estuviera (pruebas).
    private(set) var conPrisa = 0

    func destinos(_ clave: Clave, construir: () -> [EntradaPaleta]) -> [EntradaPaleta] {
        if clave != claveDestinos { (claveDestinos, destinos) = (clave, construir()) }
        return destinos
    }

    func buscables(_ clave: Clave, construir: () -> [EntradaPaleta]) -> [EntradaBuscable] {
        if clave != claveBuscables {
            preparando?.cancel()
            conPrisa += 1
            (claveBuscables, buscables) = (clave, construir().map { EntradaBuscable($0) })
        }
        return buscables
    }

    func preparar(_ clave: Clave, construir: () -> [EntradaPaleta]) async {
        guard clave != claveBuscables else { return }
        let entradas = construir(), crudos = entradas.map(\.crudo)
        preparando?.cancel()
        let tarea = Task {
            let textos = await TextoBuscable.aparte(crudos)
            // Quien haya escrito mientras tanto ya lo tiene, y quizá con otros datos.
            guard !Task.isCancelled, clave != claveBuscables else { return }
            (claveBuscables, buscables) = (clave, zip(entradas, textos).map { EntradaBuscable($0, texto: $1) })
        }
        preparando = tarea
        await tarea.value
    }
}

extension GrupoSeccion {
    /// El color con el que se reconoce el grupo donde se mezclan secciones y otras cosas.
    var familia: FamiliaColor {
        switch self {
        case .inicio: .inicio
        case .crear: .crear
        case .modelos: .modelos
        case .sistema: .sistema
        case .cuenta: .cuenta
        case .buscar: .buscar
        }
    }
}
