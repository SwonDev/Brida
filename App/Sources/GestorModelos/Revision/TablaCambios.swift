//
//  TablaCambios.swift — la tabla de líneas de un archivo, o de todos seguidos
//
//  Es una tabla de AppKit: recicla sus filas, conoce el alto de todas sin dibujarlas y salta a cualquiera, así que cien mil
//  líneas se recorren igual que diez, sean de un archivo o de doscientos. Los comentarios son vistas de SwiftUI entre las filas.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Lo que se hace con el teclado o el ratón en el código.
enum GestoRevision: Equatable {
    case comentar, siguienteArchivo, anteriorArchivo, visto, salir
    case buscar, siguienteCoincidencia, anteriorCoincidencia
    /// Todos los archivos seguidos, o uno a uno.
    case seguidos

    /// Las letras que valen en toda la revisión, no solo en el código.
    init?(letra: String) {
        switch letra.lowercased() {
        case "n": self = .siguienteArchivo
        case "p": self = .anteriorArchivo
        case "c": self = .comentar
        case "v": self = .visto
        case "t": self = .seguidos
        default: return nil
        }
    }

    /// Las que entiende `init(letra:)`.
    static let letras = CharacterSet(charactersIn: "npcvtNPCVT")
}

struct TablaCambios: NSViewRepresentable {
    let almacen: AlmacenRevision
    /// Cambia cuando cambian las filas; así SwiftUI sabe que tiene que actualizar.
    let version: Int
    /// El que se mira, si es uno solo. Nil: todos seguidos.
    let archivo: String?
    /// Si lo elegido son líneas; si no, la tabla se queda vacía debajo de lo que se enseñe.
    let conLineas: Bool
    let salto: AlmacenRevision.Salto?
    let vecesAlCodigo: Int
    let reducirMovimiento: Bool
    /// Las medidas salen de ella: si cambia con la revisión abierta, se vuelven a tomar.
    let letra: Estilo.TamanoTexto
    /// Lo que se está buscando, si se busca algo, y su versión: cambia con lo encontrado y con la coincidencia elegida.
    let busqueda: EstadoBusquedaRevision?
    let busquedaVersion: Int
    /// Los del estilo: al cambiar, se vuelve a pintar todo.
    let colores: ColoresEstilo
    let alGesto: (GestoRevision) -> Void

    func makeCoordinator() -> Coordinador { Coordinador() }

    func makeNSView(context: Context) -> NSScrollView {
        let tabla = TablaRevision()
        tabla.headerView = nil
        tabla.addTableColumn(NSTableColumn(identifier: CeldaCodigo.identificador))
        tabla.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tabla.intercellSpacing = .zero
        tabla.style = .plain
        tabla.selectionHighlightStyle = .none
        tabla.allowsMultipleSelection = true
        tabla.focusRingType = .none
        tabla.usesAutomaticRowHeights = false
        tabla.dataSource = context.coordinator
        tabla.delegate = context.coordinator
        tabla.coordinador = context.coordinator
        tabla.setAccessibilityLabel(TextosRevision.t("diff.tabla"))
        let scroll = PanelCambios()
        scroll.documentView = tabla
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.automaticallyAdjustsContentInsets = false
        InstaladorBarrasBrida.aplicar(a: scroll)
        scroll.coordinador = context.coordinator
        context.coordinator.tabla = tabla
        context.coordinator.seguirElMovimiento(de: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.actualizar(self, entorno: context.environment)
    }

    @MainActor
    final class Coordinador: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var tabla: TablaRevision?
        private var almacen: AlmacenRevision?
        private var alGesto: (GestoRevision) -> Void = { _ in }
        private var filas: [FilaRevision] = []
        private var secciones: [SeccionFilas] = []
        /// Se ven todos los archivos seguidos.
        private var todos = false
        private var entorno = EnvironmentValues()
        private var version = -1
        private var letra = Estilo.TamanoTexto.estandar
        private var archivo: String?
        private var salto: AlmacenRevision.Salto?
        private var haTenidoElTeclado = false
        private var vecesAlCodigo = 0
        private(set) var medidas = MedidasCodigo(cifras: 3)
        private var alturasPropias: [String: CGFloat] = [:]
        private var ancho: CGFloat = 0
        /// La fila que tiene el teclado, aunque haya más señaladas.
        private(set) var actual: Int?
        private var encima: Int?
        /// Los números que lleva cada línea: uno lado a lado, dos seguido.
        private var numeros = 2
        /// Los colores de sintaxis de los archivos que se han visto hace poco; el último, al final.
        private var coloreados: [(ruta: String, colores: ColoreadoRevision)] = []
        private var versionColores = -1
        private var porMirarDonde = false
        private weak var colores: ColoresEstilo?
        private weak var busqueda: EstadoBusquedaRevision?
        private var busquedaVersion = -1

        private static let altoSalto: CGFloat = 28
        /// Cuántos archivos recuerdan sus colores.
        private static let topeColoreados = 24

        private func ruta(de n: Int) -> String? { secciones.de(fila: n)?.ruta }
        /// La identidad de lo que se dibuja con SwiftUI: en otro archivo puede haber una fila igual.
        private func clave(_ n: Int) -> String { (ruta(de: n) ?? "") + "|" + filas[n].clave }

        // MARK: Poner filas

        func actualizar(_ vista: TablaCambios, entorno: EnvironmentValues) {
            almacen = vista.almacen
            alGesto = vista.alGesto
            self.entorno = entorno
            guard let tabla else { return }
            let cambiaElArchivo = vista.archivo != archivo || (vista.archivo == nil) != todos
            (archivo, todos) = (vista.archivo, vista.archivo == nil)
            ponerColoresAlDia(vista.almacen, desdeCero: cambiaElArchivo)
            if vista.version != version || vista.letra != letra {
                if vista.letra != letra { alturasPropias = [:] }
                version = vista.version
                letra = vista.letra
                poner(vista.conLineas ? vista.almacen.filas : [], vista.conLineas ? vista.almacen.secciones : [], en: tabla, desdeCero: cambiaElArchivo,
                      animar: !vista.reducirMovimiento)
                cogerElTeclado(tabla)
            }
            if colores !== vista.colores || busquedaVersion != vista.busquedaVersion || busqueda !== vista.busqueda {
                (colores, busquedaVersion, busqueda) = (vista.colores, vista.busquedaVersion, vista.busqueda)
                tabla.backgroundColor = NSColor(Estilo.superficie)
                tabla.enclosingScrollView?.backgroundColor = tabla.backgroundColor
                repintar()
            }
            if vecesAlCodigo != vista.vecesAlCodigo {
                vecesAlCodigo = vista.vecesAlCodigo
                tabla.window?.makeFirstResponder(tabla)
            }
            if let nuevo = vista.salto, nuevo != salto {
                salto = nuevo
                if let destino = nuevo.destino { ir(a: destino, en: nuevo.ruta) } else { irAlPrincipio(de: nuevo.ruta) }
            }
        }

        /// Los de un archivo se preparan cuando llega a la vista.
        private func colores(de ruta: String) -> ColoreadoRevision? {
            if let n = coloreados.lastIndex(where: { $0.ruta == ruta }) {
                if n < coloreados.count - 1 { coloreados.append(coloreados.remove(at: n)) }
                return coloreados.last?.colores
            }
            guard let almacen else { return nil }
            let nuevo = ColoreadoRevision()
            nuevo.alTerminar = { [weak self] in self?.repintar() }
            nuevo.abrir(almacen.claveColores(de: ruta)) { almacen.paraColorear(de: ruta) }
            coloreados.append((ruta, nuevo))
            if coloreados.count > Self.topeColoreados { coloreados.removeFirst() }
            return nuevo
        }

        private func ponerColoresAlDia(_ almacen: AlmacenRevision, desdeCero: Bool) {
            if desdeCero { coloreados = [] }
            guard versionColores != almacen.versionLineas else { return }
            versionColores = almacen.versionLineas
            coloreados.removeAll { almacen.claveColores(de: $0.ruta) == nil }
            for (ruta, colores) in coloreados { colores.abrir(almacen.claveColores(de: ruta)) { almacen.paraColorear(de: ruta) } }
        }

        /// Al abrir, las teclas van al código, salvo que se esté escribiendo en otro sitio.
        private func cogerElTeclado(_ tabla: TablaRevision) {
            guard !haTenidoElTeclado else { return }
            DispatchQueue.main.async { [weak self, weak tabla] in
                // Hasta que no está en su ventana no hay teclado que coger.
                guard let self, !haTenidoElTeclado, let tabla, let ventana = tabla.window else { return }
                haTenidoElTeclado = true
                guard !(ventana.firstResponder is NSTextView) else { return }
                ventana.makeFirstResponder(tabla)
            }
        }

        /// Lo primero que se ve, para dejarlo en su sitio cuando lo de encima cambia de tamaño.
        private struct Ancla {
            let ruta: String
            let clave: String
            /// Las filas desde el principio de su archivo, por si justo esa desaparece.
            let desdeSuPrincipio: Int
            /// Lo que asoma de ella por encima del borde.
            let tapado: CGFloat
        }

        private func loPrimero(_ tabla: NSTableView) -> Ancla? {
            guard todos, tabla.numberOfRows == filas.count else { return nil }
            let visible = tabla.visibleRect, n = tabla.row(at: NSPoint(x: 1, y: visible.minY + 1))
            guard visible.minY > 0, let seccion = secciones.de(fila: n) else { return nil }
            return Ancla(ruta: seccion.ruta, clave: filas[n].clave, desdeSuPrincipio: n - seccion.filas.lowerBound,
                         tapado: visible.minY - tabla.rect(ofRow: n).minY)
        }

        private func volver(a ancla: Ancla, en tabla: NSTableView) {
            guard let seccion = secciones.de(ruta: ancla.ruta) else { return }
            let misma = seccion.filas.first { filas[$0].clave == ancla.clave }
            let n = misma ?? min(seccion.filas.lowerBound + ancla.desdeSuPrincipio, seccion.filas.upperBound - 1)
            tabla.scroll(NSPoint(x: 0, y: tabla.rect(ofRow: n).minY + (misma == nil ? 0 : ancla.tapado)))
        }

        private func poner(_ nuevas: [FilaRevision], _ nuevasSecciones: [SeccionFilas], en tabla: TablaRevision, desdeCero: Bool, animar: Bool) {
            defer { mirarDonde() }
            let viejas = filas, ancla = desdeCero ? nil : loPrimero(tabla)
            // Dónde está el teclado, antes de que cambien los números de las filas.
            let cursor: (ruta: String, fila: FilaRevision, desdeSuPrincipio: Int)? = desdeCero ? nil : actual.flatMap { n in
                secciones.de(fila: n).map { ($0.ruta, viejas[n], n - $0.filas.lowerBound) }
            }
            filas = nuevas
            secciones = nuevasSecciones
            let antes = medidas
            medidas = Self.medir(nuevas, nuevasSecciones)
            numeros = nuevas.contains { if case .pareja = $0 { true } else { false } } ? 1 : 2
            medirPropias(ancho)
            if !desdeCero, antes == medidas, let cambio = Self.unaFilaDeDiferencia(viejas, nuevas) {
                let porEncima = ancla != nil && cambio < tabla.row(at: NSPoint(x: 1, y: tabla.visibleRect.minY + 1))
                let efecto: NSTableView.AnimationOptions = animar && !porEncima ? .effectFade : []
                if nuevas.count > viejas.count {
                    if let actual, actual >= cambio { self.actual = actual + 1 }
                    tabla.insertRows(at: IndexSet(integer: cambio), withAnimation: efecto)
                    if nuevas[cambio] == .redactando { tabla.scrollRowToVisible(cambio) }
                } else {
                    if let actual, actual > cambio { self.actual = actual - 1 }
                    tabla.removeRows(at: IndexSet(integer: cambio), withAnimation: efecto)
                }
                // Lo que se pone o se quita más arriba no mueve lo que se lee.
                if porEncima, let ancla, nuevas.count < viejas.count || nuevas[cambio] != .redactando { volver(a: ancla, en: tabla) }
                return
            }
            let origen = tabla.enclosingScrollView?.contentView.bounds.origin
            let suya = cursor.flatMap { nuevasSecciones.de(ruta: $0.ruta) }
            // Al abrir un hueco, sus líneas ocupan su sitio: el teclado se queda en la primera.
            let enHueco = cursor.flatMap { cursor in Self.hueco(cursor.fila) == nil ? nil : suya.map { $0.filas.lowerBound + cursor.desdeSuPrincipio } }
            encima = nil
            actual = nil
            tabla.reloadData()
            if desdeCero {
                tabla.scroll(.zero)
            } else {
                if let cursor, let suya {
                    if let sitio = cursor.fila.sitio {
                        if let fila = suya.filas.first(where: { nuevas[$0].sitio == sitio }) { senalar(fila) }
                    } else if case .archivo = cursor.fila {
                        actual = suya.filas.lowerBound
                    }
                }
                if let enHueco, nuevas.indices.contains(enHueco) {
                    if nuevas[enHueco].sitio != nil { senalar(enHueco) } else { actual = enHueco }
                }
                if let ancla { volver(a: ancla, en: tabla) } else if let origen { tabla.scroll(origen) }
            }
        }

        /// Dónde está la única fila que se ha puesto o quitado; `nil` si ha cambiado algo más.
        static func unaFilaDeDiferencia(_ viejas: [FilaRevision], _ nuevas: [FilaRevision]) -> Int? {
            guard abs(viejas.count - nuevas.count) == 1 else { return nil }
            let (corta, larga) = viejas.count < nuevas.count ? (viejas, nuevas) : (nuevas, viejas)
            let i = zip(corta, larga).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? corta.count
            return corta[i...].elementsEqual(larga[(i + 1)...]) ? i : nil
        }

        static func medir(_ filas: [FilaRevision]) -> MedidasCodigo { MedidasCodigo(cifras: cifras(filas[...])) }

        /// Todos los archivos llevan los números igual de anchos: si no, el código bailaría al pasar de uno a otro.
        static func medir(_ filas: [FilaRevision], _ secciones: [SeccionFilas]) -> MedidasCodigo {
            MedidasCodigo(cifras: secciones.map { cifras(filas[$0.filas]) }.max() ?? 0)
        }

        private static func cifras(_ filas: ArraySlice<FilaRevision>) -> Int {
            var antes: Int?, ahora: Int?
            // En cada versión los números crecen: basta con el último de cada una. Un archivo que mengua acaba en un número
            // pequeño, y los de antes son más largos.
            for fila in filas.reversed() where antes == nil || ahora == nil {
                switch fila {
                case .linea(let linea):
                    antes = antes ?? linea.antes
                    ahora = ahora ?? linea.ahora
                case .pareja(let vieja, let nueva):
                    antes = antes ?? vieja?.antes
                    ahora = ahora ?? nueva?.ahora
                default:
                    continue
                }
            }
            return String(max(antes ?? 0, ahora ?? 0)).count
        }

        func alCambiarDeAncho(_ nuevo: CGFloat) {
            guard abs(nuevo - ancho) > 0.5 else { return }
            let antes = (medidas.columnas(ancho, numeros: 2), medidas.columnas(ancho / 2, numeros: 1))
            ancho = nuevo
            alturasPropias = [:]
            medirPropias(nuevo)
            guard let tabla, !filas.isEmpty,
                  antes != (medidas.columnas(nuevo, numeros: 2), medidas.columnas(nuevo / 2, numeros: 1)) || filas.contains(where: Self.esPropia) else { return }
            let ancla = loPrimero(tabla)
            NSAnimationContext.runAnimationGroup { contexto in
                contexto.duration = 0
                tabla.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: filas.indices))
            }
            if let ancla { volver(a: ancla, en: tabla) }
        }

        // MARK: Tabla

        func numberOfRows(in tableView: NSTableView) -> Int { filas.count }

        func tableView(_ tableView: NSTableView, heightOfRow n: Int) -> CGFloat {
            switch filas[n] {
            case .linea(let linea):
                return CGFloat(linea.visible.alto(ancho: medidas.columnas(ancho, numeros: 2))) * medidas.alto
            case .pareja(let antes, let ahora):
                let columnas = medidas.columnas((ancho / 2).rounded(), numeros: 1)
                return CGFloat(max(antes?.visible.alto(ancho: columnas) ?? 1, ahora?.visible.alto(ancho: columnas) ?? 1)) * medidas.alto
            case .salto:
                return max(Self.altoSalto, medidas.alto + 8)
            case .archivo:
                return CabeceraArchivoRevision.alto
            default:
                return alturasPropias[clave(n)] ?? Self.altoSalto
            }
        }

        /// Mide los comentarios y lo demás que se dibuja con SwiftUI. Se hace antes de que la tabla pregunte: medir una vista
        /// mientras ella calcula sus filas la haría empezar otra vez a mitad.
        private func medirPropias(_ ancho: CGFloat) {
            for n in filas.indices where Self.esPropia(filas[n]) {
                let clave = clave(n)
                switch filas[n] {
                case .archivo: continue
                // Puede haber cientos, y casi ninguno está a la vista: se le guarda un sitio y se ajusta al llegar a él.
                case .aparte: if alturasPropias[clave] == nil { alturasPropias[clave] = Self.altoAparte }
                // Lo que se escribe cambia de alto con la misma identidad.
                case .redactando: alturasPropias[clave] = medir(n, ancho: ancho)
                default: if alturasPropias[clave] == nil { alturasPropias[clave] = medir(n, ancho: ancho) }
                }
            }
        }

        private static let altoAparte: CGFloat = 120

        private static func esPropia(_ fila: FilaRevision) -> Bool {
            switch fila {
            case .linea, .pareja, .salto: false
            default: true
            }
        }

        func tableView(_ tableView: NSTableView, viewFor columna: NSTableColumn?, row n: Int) -> NSView? {
            if case .archivo(let ruta) = filas[n] { return cabecera(ruta, en: tableView) }
            guard !Self.esPropia(filas[n]) else { return alojar(n) }
            let celda = tableView.makeView(withIdentifier: CeldaCodigo.identificador, owner: nil) as? CeldaCodigo ?? {
                let nueva = CeldaCodigo(frame: .zero)
                nueva.identifier = CeldaCodigo.identificador
                return nueva
            }()
            vestir(celda, n)
            return celda
        }

        private func vestir(_ celda: CeldaCodigo, _ n: Int) {
            guard let tabla else { return }
            celda.coordinador = self
            let fila = filas[n]
            let ruta = ruta(de: n)
            if case .salto(_, _, let hueco) = fila { celda.hueco = ruta.flatMap { almacen?.huecos(de: $0)[hueco] } }
            var pintura = PinturaCodigo(), pinturaAntes = PinturaCodigo()
            switch fila {
            case .linea(let linea):
                pintura = pinturaDe(linea, linea.ahora == nil ? .antes : .ahora, en: ruta)
            case .pareja(let antes, let ahora):
                if let antes { pinturaAntes = pinturaDe(antes, .antes, en: ruta) }
                if let ahora { pintura = pinturaDe(ahora, .ahora, en: ruta) }
            default:
                break
            }
            celda.poner(fila, medidas: medidas, numeros: numeros, senalada: tabla.selectedRowIndexes.contains(n),
                        actual: n == actual && tabla.tieneElTeclado && tabla.porTeclado, encima: n == encima,
                        pintura: pintura, pinturaAntes: pinturaAntes)
        }

        /// Los colores y las coincidencias de una línea, en la versión en la que se enseña. Los colores que aún no se han
        /// calculado se piden: la línea se pinta sin ellos y se vuelve a pintar cuando llegan.
        private func pinturaDe(_ linea: LineaRevision, _ lado: LadoRevision, en ruta: String?) -> PinturaCodigo {
            var pintura = PinturaCodigo()
            guard let ruta else { return pintura }
            // Una parte de en medio de una línea larguísima no se sabe con qué empieza.
            if !linea.sigue, let numero = lado == .antes ? linea.antes : linea.ahora {
                pintura.colores = colores(de: ruta)?.tramos(linea.visible.texto, SitioLinea(lado: lado, numero: numero)) ?? []
            }
            if let busqueda, let sitio = linea.sitio {
                let resultado = busqueda.resultado
                for n in resultado.indices(de: LineaHallada(ruta: ruta, sitio: sitio, parte: linea.parte)) {
                    if n == busqueda.seleccion { pintura.actual = resultado.coincidencias[n].rango } else { pintura.rangos.append(resultado.coincidencias[n].rango) }
                }
            }
            return pintura
        }

        /// Se señalan líneas, y de un solo archivo: un comentario habla de uno.
        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection propuestas: IndexSet) -> IndexSet {
            let lineas = propuestas.filteredIndexSet { filas.indices.contains($0) && filas[$0].sitio != nil }
            let desde = actual.flatMap { lineas.contains($0) ? $0 : nil } ?? lineas.last
            guard let suyas = desde.flatMap({ secciones.de(fila: $0) })?.filas else { return lineas }
            return lineas.filteredIndexSet { suyas.contains($0) }
        }

        private static func hueco(_ fila: FilaRevision) -> Int? { if case .salto(_, _, let hueco) = fila { hueco } else { nil } }

        func tableViewSelectionDidChange(_ aviso: Notification) {
            guard let tabla else { return }
            if let ultima = tabla.selectedRowIndexes.last, !tabla.selectedRowIndexes.contains(actual ?? -1) { actual = ultima }
            // Lo señalado es siempre del archivo elegido.
            if todos, !tabla.selectedRowIndexes.isEmpty, let suya = actual.flatMap(ruta(de:)) { almacen?.seLee(arriba: almacen?.arriba ?? suya, cursor: suya) }
            almacen?.senaladas = tabla.selectedRowIndexes.compactMap { filas.indices.contains($0) ? filas[$0].sitio : nil }
            repintar()
        }

        /// Vuelve a dibujar las filas a la vista: solo cambia lo señalado.
        func repintar() {
            tabla?.enumerateAvailableRowViews { fila, n in
                guard let celda = fila.view(atColumn: 0) as? CeldaCodigo, self.filas.indices.contains(n) else { return }
                self.vestir(celda, n)
            }
        }

        // MARK: Filas de SwiftUI

        /// Solo lo que usan sus controles. El entorno entero lleva también el foco de la ventana: el comentario
        /// lo pediría para ella, el campo se quedaría sin teclado y se encendería el aro de todos los botones.
        private func conSuEntorno(_ vista: some View) -> AnyView {
            AnyView(vista
                .environment(\.locale, entorno.locale)
                .environment(\.bordesSuaves, entorno.bordesSuaves)
                .environment(\.disposicionBrida, entorno.disposicionBrida)
                .environment(\.reducirMovimientoBrida, entorno.reducirMovimientoBrida))
        }

        private func contenido(_ n: Int, ancho: CGFloat) -> AnyView? {
            guard let almacen, let ruta = ruta(de: n) else { return nil }
            let fila = filas[n]
            // Una imagen que ya se vio guarda su sitio mientras se vuelve a abrir: si no, lo de debajo daría un salto.
            let suelo: CGFloat? = if case .aparte = fila { alturasPropias[clave(n)] } else { nil }
            return conSuEntorno(FilaPropiaRevision(fila: fila, ruta: ruta, almacen: almacen, sangria: medidas.codigo(numeros: numeros))
                .frame(width: max(ancho, 1), alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: suelo == Self.altoAparte ? nil : suelo, alignment: .top))
        }

        private static let identificadorCabecera = NSUserInterfaceItemIdentifier("archivo")

        /// La de un archivo entre los demás. Se recicla: al pasar deprisa se cruzan muchas.
        private func cabecera(_ ruta: String, en tabla: NSTableView) -> NSView? {
            guard let almacen else { return nil }
            let vista = conSuEntorno(CabeceraArchivoRevision(almacen: almacen, ruta: ruta, sitio: .entreLosDemas).id(ruta))
            if let hecha = tabla.makeView(withIdentifier: Self.identificadorCabecera, owner: nil) as? NSHostingView<AnyView> {
                hecha.rootView = vista
                return hecha
            }
            let nueva = NSHostingView(rootView: vista)
            nueva.sizingOptions = []
            nueva.identifier = Self.identificadorCabecera
            return nueva
        }

        private func medir(_ n: Int, ancho: CGFloat) -> CGFloat {
            guard let vista = contenido(n, ancho: ancho) else { return Self.altoSalto }
            let medida = NSHostingController(rootView: vista).sizeThatFits(in: CGSize(width: ancho, height: 10_000))
            return max(1, medida.height.rounded(.up))
        }

        private func alojar(_ n: Int) -> NSView? {
            guard let vista = contenido(n, ancho: ancho) else { return nil }
            let clave = clave(n)
            // De un archivo que aún no se ha leído solo se sabe que cambia: se lee al llegar a él.
            if case .aparte(let ruta) = filas[n] { DispatchQueue.main.async { [weak self] in self?.almacen?.haceFalta(ruta) } }
            let anfitrion = NSHostingView(rootView: vista.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { [weak self] alto in
                // En la vuelta siguiente: ahora la tabla puede estar colocando esta misma fila.
                DispatchQueue.main.async { self?.crecer(clave, a: alto.rounded(.up)) }
            })
            anfitrion.sizingOptions = []
            return anfitrion
        }

        /// Un comentario ocupa más renglones mientras se escribe.
        private func crecer(_ clave: String, a alto: CGFloat) {
            guard alto > 0, let antes = alturasPropias[clave], abs(antes - alto) > 0.5, let tabla,
                  let n = filas.indices.first(where: { Self.esPropia(filas[$0]) && self.clave($0) == clave }) else { return }
            alturasPropias[clave] = alto
            let arriba = tabla.visibleRect.minY, asoma = tabla.rect(ofRow: n).minY < arriba
            NSAnimationContext.runAnimationGroup { contexto in
                contexto.duration = 0
                tabla.noteHeightOfRows(withIndexesChanged: IndexSet(integer: n))
            }
            // Se ha llegado a ella desde abajo: lo que se estaba leyendo se queda donde estaba.
            if todos, asoma { tabla.scroll(NSPoint(x: 0, y: max(0, arriba + alto - antes))) }
        }

        // MARK: Moverse

        private func senalar(_ n: Int, extender: Bool = false) {
            guard let tabla else { return }
            actual = n
            tabla.selectRowIndexes(IndexSet(integer: n), byExtendingSelection: extender)
            repintar()
        }

        /// Deja arriba lo primero del archivo. Su cabecera queda justo encima, tapada por la que está siempre.
        private func irAlPrincipio(de ruta: String) {
            guard let tabla, let seccion = secciones.de(ruta: ruta) else { return }
            let conCabecera = filas[seccion.filas.lowerBound] == .archivo(ruta)
            tabla.deselectAll(nil)
            // El teclado se queda en la cabecera: al bajar, la primera línea es la suya.
            actual = conCabecera ? seccion.filas.lowerBound : nil
            let cabecera = tabla.rect(ofRow: seccion.filas.lowerBound)
            tabla.scroll(NSPoint(x: 0, y: conCabecera ? cabecera.maxY : cabecera.minY))
            repintar()
            mirarDonde()
        }

        private func ir(a destino: AlmacenRevision.Destino, en ruta: String) {
            guard let tabla, let suyas = secciones.de(ruta: ruta)?.filas, let primera = suyas.first(where: { filas[$0].ensena(destino.sitio) }) else { return }
            senalar(primera)
            let n = min(primera + destino.parte, suyas.upperBound - 1), rect = tabla.rect(ofRow: n)
            // Una línea larga ocupa muchos renglones: se va al suyo.
            var altura = rect.midY
            if let letras = destino.letras, let renglon = renglon(de: letras.lowerBound, en: filas[n], destino.sitio.lado) {
                altura = rect.minY + (CGFloat(renglon) + 0.5) * medidas.alto
            }
            // Si ya se ve, no se mueve nada: saltar de una coincidencia a la de al lado no marea.
            let visible = tabla.visibleRect
            if destino.letras == nil || !(visible.minY + medidas.alto...max(visible.minY + medidas.alto, visible.maxY - medidas.alto * 2)).contains(altura) {
                tabla.scroll(NSPoint(x: 0, y: max(0, altura - visible.height / 3)))
            }
            if destino.tomarElTeclado { tabla.window?.makeFirstResponder(tabla) }
        }

        private func renglon(de letra: Int, en fila: FilaRevision, _ lado: LadoRevision) -> Int? {
            let linea: LineaRevision?, columnas: Int
            switch fila {
            case .linea(let suya): (linea, columnas) = (suya, medidas.columnas(ancho, numeros: 2))
            case .pareja(let antes, let ahora): (linea, columnas) = (lado == .antes ? antes : ahora, medidas.columnas((ancho / 2).rounded(), numeros: 1))
            default: return nil
            }
            return linea?.visible.renglones(ancho: columnas).firstIndex { $0.contains(letra) }
        }

        /// La línea siguiente o la anterior; con `extender`, se añade a lo señalado. En un hueco se para, para poder abrirlo.
        func mover(_ paso: Int, extender: Bool = false) {
            guard let tabla, !filas.isEmpty else { return }
            var n = actual.map { $0 + paso } ?? primeraALaVista(tabla)
            while filas.indices.contains(n), filas[n].sitio == nil, extender || Self.hueco(filas[n]) == nil { n += paso }
            guard filas.indices.contains(n) else { return }
            // Lo señalado no pasa de un archivo a otro.
            if extender, let actual, ruta(de: actual) != ruta(de: n) { return }
            if Self.hueco(filas[n]) != nil {
                tabla.deselectAll(nil)
                actual = n
                repintar()
            } else {
                senalar(n, extender: extender)
            }
            tabla.scrollRowToVisible(n)
        }

        // MARK: Por dónde se va leyendo

        func seguirElMovimiento(de clip: NSClipView) {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(seHaMovido), name: NSView.boundsDidChangeNotification, object: clip)
        }

        @objc private func seHaMovido() { mirarDonde() }

        /// Una vez por vuelta: la vista también se mueve mientras SwiftUI la pone al día, y entonces no se le puede cambiar nada.
        private func mirarDonde() {
            guard todos, !porMirarDonde else { return }
            porMirarDonde = true
            DispatchQueue.main.async { [weak self] in
                self?.porMirarDonde = false
                self?.decirDonde()
            }
        }

        private func decirDonde() {
            // Si aún no se ha ido a donde se ha pedido, lo que se ve es de antes.
            guard todos, let tabla, let almacen, almacen.salto == salto, !secciones.isEmpty else { return }
            let visible = tabla.visibleRect
            guard visible.height > 1, var n = Optional(tabla.row(at: NSPoint(x: 1, y: visible.minY + 1))), filas.indices.contains(n) else { return }
            // Mientras asome su cabecera, arriba sigue el anterior: la que está siempre la tapa al pasar.
            if case .archivo = filas[n], n > 0 { n -= 1 }
            guard let arriba = ruta(de: n) else { return }
            let cursor = actual.flatMap { filas.indices.contains($0) && tabla.rect(ofRow: $0).intersects(visible) ? ruta(de: $0) : nil }
            // Lo señalado en otro archivo que ya no se ve se suelta: C y V hablan del que se tiene delante.
            if cursor == nil, let actual, ruta(de: actual) != arriba {
                self.actual = nil
                tabla.deselectAll(nil)
            }
            almacen.seLee(arriba: arriba, cursor: cursor)
        }

        private func primeraALaVista(_ tabla: NSTableView) -> Int { max(0, tabla.rows(in: tabla.visibleRect).location) }

        func pasar(por punto: NSPoint?) {
            let nueva = punto.flatMap { punto in tabla.map { $0.row(at: punto) } }.flatMap { $0 >= 0 ? $0 : nil }
            guard nueva != encima else { return }
            encima = nueva
            repintar()
        }

        /// `true` si se ha pulsado el botón de comentar de una línea.
        func pulsar(_ punto: NSPoint) -> Bool {
            if let n = encima, filas.indices.contains(n), let hueco = Self.hueco(filas[n]) {
                almacen?.abrirHueco(hueco, en: ruta(de: n))
                return true
            }
            guard let tabla, let n = encima, filas.indices.contains(n), filas[n].sitio != nil,
                  let celda = tabla.view(atColumn: 0, row: n, makeIfNecessary: false) as? CeldaCodigo,
                  celda.zonaDeComentar().contains(celda.convert(punto, from: tabla)) else { return false }
            // Si la línea es una de las señaladas, se comentan todas.
            if !tabla.selectedRowIndexes.contains(n) { senalar(n) }
            alGesto(.comentar)
            return true
        }

        /// Lo que pide VoiceOver en una fila: abrir el hueco, comentar la línea o copiarla.
        func hacer(_ que: AccionCelda, en celda: CeldaCodigo) {
            guard let tabla else { return }
            let n = tabla.row(for: celda)
            guard filas.indices.contains(n) else { return }
            if let hueco = Self.hueco(filas[n]) {
                almacen?.abrirHueco(hueco, en: ruta(de: n))
                return
            }
            if !tabla.selectedRowIndexes.contains(n) { senalar(n) }
            switch que {
            case .comentar: alGesto(.comentar)
            case .copiar: copiar()
            }
        }

        func gesto(_ gesto: GestoRevision) {
            // Sobre un hueco no hay nada que comentar: se abre.
            if gesto == .comentar, let actual, filas.indices.contains(actual), let hueco = Self.hueco(filas[actual]),
               tabla?.selectedRowIndexes.isEmpty == true {
                almacen?.abrirHueco(hueco, en: ruta(de: actual))
                return
            }
            // Escape suelta primero lo señalado; sin nada señalado, sale.
            if gesto == .salir, let tabla, !tabla.selectedRowIndexes.isEmpty { return tabla.deselectAll(nil) }
            alGesto(gesto)
        }

        func copiar() {
            guard let almacen else { return }
            let texto = almacen.original(almacen.senaladas)
            guard !texto.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(texto, forType: .string)
        }

        func menu(en punto: NSPoint, pantalla: CGPoint) {
            guard let tabla else { return }
            let n = tabla.row(at: punto)
            guard filas.indices.contains(n), filas[n].sitio != nil else { return }
            if !tabla.selectedRowIndexes.contains(n) { senalar(n) }
            PresentadorMenuBrida.compartido.abrir(
                dueno: idMenu, titulo: TextosRevision.t("diff.tabla"),
                acciones: [
                    AccionMenuBrida(titulo: TextosRevision.t("comentar")) { [weak self] in self?.alGesto(.comentar) },
                    AccionMenuBrida(titulo: TextosRevision.t("copiar")) { [weak self] in self?.copiar() },
                ],
                ancla: CGRect(origin: pantalla, size: .zero), ventana: tabla.window)
        }

        private let idMenu = UUID()
    }
}

/// El panel que contiene la tabla. El ancho se toma de él: la tabla cambia el suyo varias veces mientras coloca sus filas, y
/// volver a medirlas entonces la haría empezar otra vez a mitad.
final class PanelCambios: NSScrollView {
    weak var coordinador: TablaCambios.Coordinador?

    override func tile() {
        super.tile()
        coordinador?.alCambiarDeAncho(contentView.bounds.width)
    }
}

/// La tabla, con sus teclas. Las letras solas valen aquí porque aquí no se escribe.
final class TablaRevision: NSTableView {
    weak var coordinador: TablaCambios.Coordinador?
    private var zona: NSTrackingArea?

    /// El aro solo se enseña a quien se mueve con el teclado.
    private(set) var porTeclado = false

    var tieneElTeclado: Bool { window?.firstResponder === self && window?.isKeyWindow == true }

    override func becomeFirstResponder() -> Bool {
        let hecho = super.becomeFirstResponder()
        if NSApp.currentEvent?.type == .keyDown { porTeclado = true }
        // Todavía no consta como quien tiene el teclado.
        DispatchQueue.main.async { [weak self] in
            guard let self, tieneElTeclado else { return }
            if coordinador?.actual == nil, porTeclado { coordinador?.mover(1) } else { coordinador?.repintar() }
        }
        return hecho
    }

    override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.coordinador?.repintar() }
        return super.resignFirstResponder()
    }

    /// Llega a toda la ventana, esté donde esté el teclado.
    override func performKeyEquivalent(with evento: NSEvent) -> Bool { atender(evento) || super.performKeyEquivalent(with: evento) }

    /// ⌘G va a la coincidencia siguiente y ⇧⌘G a la anterior.
    private func atender(_ evento: NSEvent) -> Bool {
        let modificadores = evento.modifierFlags.intersection([.command, .control, .option, .shift])
        guard evento.type == .keyDown, evento.charactersIgnoringModifiers?.lowercased() == "g", modificadores.subtracting(.shift) == .command,
              let coordinador else { return false }
        coordinador.gesto(modificadores.contains(.shift) ? .anteriorCoincidencia : .siguienteCoincidencia)
        return true
    }

    override func keyDown(with evento: NSEvent) {
        let modificadores = evento.modifierFlags.intersection([.command, .control, .option])
        if modificadores == [.command], evento.charactersIgnoringModifiers?.lowercased() == "f" { coordinador?.gesto(.buscar); return }
        if atender(evento) { return }
        guard modificadores.isEmpty, let coordinador else { return super.keyDown(with: evento) }
        porTeclado = true
        let extender = evento.modifierFlags.contains(.shift)
        switch evento.specialKey {
        case .downArrow: return coordinador.mover(1, extender: extender)
        case .upArrow: return coordinador.mover(-1, extender: extender)
        case .carriageReturn, .enter: return coordinador.gesto(.comentar)
        default: break
        }
        // Escape no es una tecla especial para AppKit.
        if evento.keyCode == 53 { return coordinador.gesto(.salir) }
        let letra = evento.charactersIgnoringModifiers?.lowercased() ?? ""
        switch letra {
        case "j": coordinador.mover(1, extender: extender)
        case "k": coordinador.mover(-1, extender: extender)
        default:
            if let gesto = GestoRevision(letra: letra) { coordinador.gesto(gesto) } else { super.keyDown(with: evento) }
        }
    }

    @objc func copy(_ sender: Any?) { coordinador?.copiar() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? !selectedRowIndexes.isEmpty : super.validateUserInterfaceItem(item)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let zona { removeTrackingArea(zona) }
        let nueva = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                   owner: self)
        addTrackingArea(nueva)
        zona = nueva
    }

    override func mouseMoved(with evento: NSEvent) { coordinador?.pasar(por: convert(evento.locationInWindow, from: nil)) }
    override func mouseExited(with evento: NSEvent) { coordinador?.pasar(por: nil) }

    override func mouseDown(with evento: NSEvent) {
        let punto = convert(evento.locationInWindow, from: nil)
        porTeclado = false
        coordinador?.pasar(por: punto)
        if coordinador?.pulsar(punto) == true { return }
        super.mouseDown(with: evento)
    }

    override func rightMouseDown(with evento: NSEvent) {
        guard let window else { return }
        coordinador?.menu(en: convert(evento.locationInWindow, from: nil), pantalla: window.convertPoint(toScreen: evento.locationInWindow))
    }
}
