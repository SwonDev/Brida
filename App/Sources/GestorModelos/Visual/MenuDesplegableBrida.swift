//
//  MenuDesplegableBrida.swift — lista desplegable y menú contextual propios
//
//  Sustituye a la lista del sistema de `Menu` y `Picker(.menu)` y a los menús
//  contextuales del sistema. Esquinas rectas, borde de 1 pt, filas mono y
//  resaltado invertido, como el resto de superposiciones.
//
//  Se dibuja en un panel sin bordes por encima de la ventana, para que ningún
//  `ScrollView` lo recorte y quepa siempre en la pantalla. El panel nunca pasa
//  a ser ventana clave: el primer respondedor sigue en la ventana, y así
//  Copiar o Pegar llegan al campo correcto. Mientras está abierto, un monitor
//  local recibe el teclado (flechas, Inicio/Fin, Retorno, Espacio, Esc y
//  búsqueda por letra) y los clics. Un clic fuera lo cierra y no llega a la
//  ventana, como en el menú del sistema. VoiceOver lo ve con el rol de menú y
//  cada opción como elemento de menú.
//
//  Este archivo contiene la lógica (navegación, colocación y presentador);
//  el panel, los monitores de teclado y ratón, la accesibilidad, la vista y el
//  ancla están en `MenuDesplegableBrida+Panel.swift`.
//

import AppKit
import GestorModelosCore
import SwiftUI

// MARK: - Navegación (lógica pura)

/// Fila resaltada y búsqueda por letra. Las opciones deshabilitadas se saltan.
nonisolated struct NavegacionMenuBrida: Equatable, Sendable {
    enum Tecla: Equatable, Sendable {
        case abajo, arriba, primera, ultima, activar, cerrar, ignorar
        case letra(String)
    }

    enum Resultado: Equatable, Sendable { case nada, activar(Int), cerrar }

    /// Tras esta pausa, una letra empieza una búsqueda nueva.
    static let pausaBusqueda: TimeInterval = 0.8

    let titulos: [String]
    let habilitadas: [Bool]
    var resaltada: Int?
    private var prefijo = ""
    private var ultimaLetra = Date.distantPast

    init(titulos: [String], habilitadas: [Bool], resaltada: Int? = nil) {
        self.titulos = titulos
        self.habilitadas = habilitadas
        self.resaltada = resaltada.flatMap { habilitadas.indices.contains($0) && habilitadas[$0] ? $0 : nil }
    }

    mutating func aplicar(_ tecla: Tecla, ahora: Date = Date()) -> Resultado {
        switch tecla {
        case .abajo: mover(1)
        case .arriba: mover(-1)
        case .primera: resaltada = siguiente(desde: -1, paso: 1)
        case .ultima: resaltada = siguiente(desde: titulos.count, paso: -1)
        case .activar: return resaltada.map(Resultado.activar) ?? .nada
        case .cerrar: return .cerrar
        case .letra(let letra): buscar(letra, ahora: ahora)
        case .ignorar: break
        }
        return .nada
    }

    /// Siguiente habilitada en la dirección del paso, dando la vuelta.
    private mutating func mover(_ paso: Int) {
        let desde = resaltada ?? (paso > 0 ? -1 : titulos.count)
        resaltada = siguiente(desde: desde, paso: paso, vuelta: true) ?? resaltada
    }

    private func siguiente(desde: Int, paso: Int, vuelta: Bool = false) -> Int? {
        let total = titulos.count
        guard total > 0 else { return nil }
        var indice = desde
        for _ in 0..<total {
            indice += paso
            if vuelta { indice = (indice % total + total) % total }
            guard titulos.indices.contains(indice) else { return nil }
            if habilitadas[indice] { return indice }
        }
        return nil
    }

    /// Prefijo acumulado sin tildes ni mayúsculas; repetir la misma letra
    /// recorre las opciones que empiezan por ella.
    private mutating func buscar(_ letra: String, ahora: Date) {
        let tecla = Self.normalizar(letra)
        guard !tecla.isEmpty else { return }
        prefijo = ahora.timeIntervalSince(ultimaLetra) < Self.pausaBusqueda ? prefijo + tecla : tecla
        ultimaLetra = ahora
        let repetida = Set(prefijo).count == 1
        let buscado = repetida ? String(prefijo.prefix(1)) : prefijo
        // Con una letra (o la misma repetida) se busca a partir de la siguiente;
        // al ampliar el prefijo, desde la actual.
        let salto = repetida ? 1 : 0
        let inicio = (resaltada ?? -1) + salto
        let total = titulos.count
        for paso in 0..<total {
            let indice = ((inicio + paso) % total + total) % total
            if habilitadas[indice], Self.normalizar(titulos[indice]).hasPrefix(buscado) {
                resaltada = indice
                return
            }
        }
    }

    static func normalizar(_ texto: String) -> String {
        texto.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_ES"))
    }
}

// MARK: - Colocación (lógica pura)

/// Marco del menú en coordenadas de pantalla de AppKit (origen abajo).
nonisolated enum ColocacionMenuBrida {
    static let margen: CGFloat = 4
    static let separacion: CGFloat = 2

    /// Debajo del ancla y alineado a su borde izquierdo; si no cabe, encima;
    /// si no cabe en ninguno de los dos, en el lado con más sitio y recortado
    /// (las filas que no caben se recorren con las flechas o la rueda).
    static func marco(tamano: CGSize, ancla: CGRect, pantalla: CGRect,
                      separacion: CGFloat = ColocacionMenuBrida.separacion,
                      alinearDerecha: Bool = false) -> CGRect {
        let util = pantalla.insetBy(dx: margen, dy: margen)
        let ancho = min(tamano.width, util.width)
        let origenPreferido = alinearDerecha ? ancla.maxX - ancho : ancla.minX
        var x = min(origenPreferido, util.maxX - ancho)
        x = max(util.minX, x)

        let abajo = ancla.minY - separacion - util.minY
        let arriba = util.maxY - (ancla.maxY + separacion)
        let alto: CGFloat
        let y: CGFloat
        if tamano.height <= abajo {
            alto = tamano.height
            y = ancla.minY - separacion - alto
        } else if tamano.height <= arriba {
            alto = tamano.height
            y = ancla.maxY + separacion
        } else if abajo >= arriba {
            alto = max(0, abajo)
            y = util.minY
        } else {
            alto = max(0, arriba)
            y = ancla.maxY + separacion
        }
        // Un ancla fuera de la pantalla no saca el menú de ella.
        let altoFinal = min(alto, util.height)
        let yFinal = min(max(util.minY, y), util.maxY - altoFinal)
        return CGRect(x: x, y: yFinal, width: ancho, height: altoFinal)
    }
}

// MARK: - Presentador

/// Menú abierto (como mucho uno en toda la app) y su panel.
@Observable
@MainActor
final class PresentadorMenuBrida {
    static var compartido: PresentadorMenuBrida { EstadoPorTarea.dePrueba?.menu ?? base }
    private static let base = PresentadorMenuBrida()

    static let altoFila: CGFloat = 24
    /// La regla entre dos grupos, con su aire.
    static let altoSeparador: CGFloat = 9
    static let relleno: CGFloat = 4
    static let anchoMinimo: CGFloat = 160

    /// Quien abrió el menú (para pintar el disparador como abierto).
    private(set) var dueno: UUID?
    /// La ventana desde la que se abrió.
    @ObservationIgnored private weak var ventana: NSWindow?
    private(set) var titulo = ""
    private(set) var acciones: [AccionMenuBrida] = []
    private(set) var navegacion = NavegacionMenuBrida(titulos: [], habilitadas: [])
    /// Primera fila visible y número de filas que caben.
    private(set) var inicio = 0
    private(set) var visibles = 0

    @ObservationIgnored var panel: PanelFlotanteBrida?
    @ObservationIgnored var contenedor: ContenedorMenuBrida?
    @ObservationIgnored var anfitrion: NSHostingView<AnyView>?
    @ObservationIgnored var monitores: MonitoresPanelBrida?

    var estaAbierto: Bool { dueno != nil }

    /// Si el menú abierto salió de esa ventana o de un panel suyo.
    func estaAbierto(en ventana: NSWindow) -> Bool { estaAbierto && ventana.abarca(self.ventana) }

    /// Las reglas entre grupos solo van cuando cabe el menú entero: recorriéndolo por filas saltarían de sitio.
    func separaAntes(de indice: Int) -> Bool {
        indice > 0 && visibles == acciones.count && acciones[indice].abreGrupo
    }

    /// Distancia del borde de arriba del panel al de la fila.
    private func arriba(de indice: Int) -> CGFloat {
        let reglas = (inicio...max(inicio, indice)).count { separaAntes(de: $0) }
        return Self.relleno + CGFloat(indice - inicio) * Self.altoFila + CGFloat(reglas) * Self.altoSeparador
    }

    /// Las pruebas preparan el panel sin ponerlo en pantalla ni instalar monitores.
    @ObservationIgnored var mostrarEnPantalla = true
    var contenedorAccesible: ContenedorMenuBrida? { contenedor }

    /// Abre el menú bajo `ancla` (rectángulo de pantalla). `resaltar` es la
    /// fila resaltada al abrir: la elegida, o la primera si se abre con teclado.
    func abrir(dueno: UUID, titulo: String, acciones: [AccionMenuBrida], ancla: CGRect,
               ventana: NSWindow?, anchoMinimo: CGFloat = 0, resaltar: Int? = nil,
               alinearMenuDerecha: Bool = false) {
        cerrar(animar: false)
        guard !acciones.isEmpty, let ventana = ventana ?? NSApp.keyWindow else { return }
        Self.capturaHecha = Self.menuDeCaptura != nil
        self.dueno = dueno
        self.ventana = ventana
        self.titulo = titulo
        self.acciones = acciones
        navegacion = NavegacionMenuBrida(titulos: acciones.map(\.titulo), habilitadas: acciones.map(\.habilitada),
                                         resaltada: resaltar)
        inicio = 0
        visibles = acciones.count

        let panel = self.panel ?? crearPanel()
        panel.appearance = ventana.effectiveAppearance
        let oscuro = ventana.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let vista = VistaMenuDesplegableBrida(presentador: self)
            .environment(\.colorScheme, oscuro ? .dark : .light)
        anfitrion?.rootView = AnyView(vista)
        // El anfitrión del panel mide con `sizingOptions` vacías y devuelve 0; esta copia mide el
        // ancho real de la opción más larga para que ninguna quede recortada.
        let medidor = NSHostingView(rootView: vista)
        medidor.layoutSubtreeIfNeeded()
        let medida = medidor.fittingSize
        let tamano = CGSize(width: ceil(max(medida.width, anchoMinimo, Self.anchoMinimo)),
                            height: CGFloat(acciones.count) * Self.altoFila + 2 * Self.relleno
                                + CGFloat(acciones.dropFirst().count { $0.abreGrupo }) * Self.altoSeparador)
        let pantalla = (NSScreen.screens.first { $0.frame.intersects(ancla) } ?? ventana.screen ?? NSScreen.main)?
            .visibleFrame ?? ventana.frame
        var marco = ColocacionMenuBrida.marco(tamano: tamano, ancla: ancla, pantalla: pantalla,
                                              alinearDerecha: alinearMenuDerecha)
        let cabeEntero = marco.height >= tamano.height
        visibles = cabeEntero ? acciones.count
            : max(1, min(acciones.count, Int((marco.height - 2 * Self.relleno) / Self.altoFila)))
        let alto = cabeEntero || visibles == acciones.count
            ? tamano.height : CGFloat(visibles) * Self.altoFila + 2 * Self.relleno
        if marco.minY < ancla.minY { marco.origin.y = marco.maxY - alto } // abierto hacia abajo: crece desde el ancla
        marco.size.height = alto
        mantenerVisible()

        panel.setFrame(marco, display: true)
        contenedor?.reconstruirAccesibilidad(total: acciones.count)
        guard mostrarEnPantalla else { return }
        instalarMonitores(ventana: ventana)
        // Sale de su botón; con el teclado, en seco. Responde a las teclas desde el primer instante.
        let enSeco = MovimientoBrida.desdeTeclado
        AparicionPanelBrida.preparar(panel, enSeco: enSeco)
        panel.orderFront(nil)
        AparicionPanelBrida.mostrar(panel, ancla: ancla, enSeco: enSeco)
        if let contenedor { NSAccessibility.post(element: contenedor, notification: .created) }
        anunciarResaltada()
    }

    /// Cierra sin ejecutar nada. La salida usa el token de salida.
    func cerrar(animar: Bool = true) {
        quitarMonitores()
        guard dueno != nil else { return }
        dueno = nil
        ventana = nil
        guard let panel else { return }
        AparicionPanelBrida.ocultar(panel, enSeco: !animar || MovimientoBrida.desdeTeclado) { [weak self] in
            // Se pudo volver a abrir mientras se iba.
            if self?.dueno == nil { panel.orderOut(nil) }
        }
    }

    /// Ejecuta la opción y cierra; la acción no espera a la animación.
    func activar(_ indice: Int) {
        guard acciones.indices.contains(indice), acciones[indice].habilitada else { return }
        let accion = acciones[indice].accion
        cerrar()
        accion()
    }

    func resaltar(_ indice: Int?) {
        let valido = indice.flatMap { acciones.indices.contains($0) && acciones[$0].habilitada ? $0 : nil }
        guard navegacion.resaltada != valido else { return }
        navegacion.resaltada = valido
        anunciarResaltada()
    }

    func desplazar(_ filas: Int) {
        inicio = min(max(0, inicio + filas), max(0, acciones.count - visibles))
    }

    /// Fila bajo un punto del contenedor (coordenadas invertidas).
    func fila(en punto: CGPoint) -> Int? {
        (inicio..<min(acciones.count, inicio + visibles)).first { indice in
            let y = arriba(de: indice)
            return punto.y >= y && punto.y < y + Self.altoFila
        }
    }

    /// Marco de pantalla de una fila visible (VoiceOver).
    func marcoPantalla(fila indice: Int) -> CGRect {
        guard let panel, indice >= inicio, indice < inicio + visibles else { return .zero }
        let marco = panel.frame
        let y = marco.maxY - arriba(de: indice) - Self.altoFila
        return CGRect(x: marco.minX, y: y, width: marco.width, height: Self.altoFila)
    }

    // MARK: Teclado y ratón

    /// Devuelve `true` si el evento sigue su camino.
    func manejarTecla(_ evento: NSEvent) -> Bool {
        if evento.modifierFlags.contains(.command) {
            cerrar(animar: false)
            return true
        }
        switch navegacion.aplicar(Self.tecla(de: evento)) {
        case .activar(let indice): activar(indice)
        case .cerrar: cerrar()
        case .nada:
            mantenerVisible()
            anunciarResaltada()
        }
        return false
    }

    private func mantenerVisible() {
        guard let resaltada = navegacion.resaltada else { return }
        if resaltada < inicio { inicio = resaltada }
        if resaltada >= inicio + visibles { inicio = resaltada - visibles + 1 }
    }

    // MARK: Captura

    /// `--menu-abierto=<título>`: solo para capturas, abre ese menú al aparecer.
    static let menuDeCaptura = ArgumentosCaptura.valor("menu-abierto")
    private static var capturaHecha = false

    /// `true` si se pidió este menú y aún no se abrió (no consume la petición:
    /// la vista puede aparecer varias veces mientras carga la sección).
    /// Marca la petición de captura como atendida (la usa también el popover de filtros).
    static func marcarCapturaHecha() { capturaHecha = true }

    static func debeAbrirParaCaptura(_ titulo: String) -> Bool {
        guard !capturaHecha, let pedido = menuDeCaptura, !pedido.isEmpty else { return false }
        let normalizado = NavegacionMenuBrida.normalizar(titulo)
        let buscado = NavegacionMenuBrida.normalizar(pedido)
        return normalizado == buscado
            || normalizado.hasPrefix(buscado + ":")
            || normalizado.hasPrefix(buscado + " (")
    }
}
