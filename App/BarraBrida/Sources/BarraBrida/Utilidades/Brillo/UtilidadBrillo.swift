//
//  UtilidadBrillo.swift — atenuar cada pantalla y mover el brillo real de las de Apple
//
//  Atenuar vive en la tabla gamma de la conexión: si la barra se cierra o se cae, macOS devuelve sola cada pantalla a su
//  tabla de antes. El brillo real de las pantallas de Apple se pide con las teclas de brillo del sistema, que es lo único
//  que permiten las API públicas; donde macOS no deja cambiarlo se dice y se ofrece atenuar.
//

import AppKit
import CoreGraphics
import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class UtilidadBrillo: UtilidadBarra {
    enum Objetivo: Hashable, Sendable {
        case todas
        case pantalla(CGDirectDisplayID)
    }

    /// El nivel más bajo al que se puede atenuar una pantalla: un 20 % de su luz.
    static let minimo = 0.2
    static let paso = 0.05
    /// La atenuación que pone el botón de la fila.
    static let atenuacionRapida = 0.6
    static let accionSubir = "subir"
    static let accionBajar = "bajar"

    let id = IdUtilidadBarra.brillo
    private(set) var pantallas: [PantallaBrillo] = []
    private(set) var niveles: [CGDirectDisplayID: Double] = [:]
    /// Pantallas donde macOS no ha dejado aplicar la tabla gamma.
    private(set) var sinGamma: Set<CGDirectDisplayID> = []
    private(set) var seleccion: Objetivo = .todas
    /// Por qué no se ha podido hacer lo último, o dónde no se puede cambiar el brillo real.
    private(set) var nota: String?
    /// Si la pantalla está enseñando los atajos de las dos acciones de brillo real.
    var enAtajos = false
    var dentro: PantallaInterior? {
        enAtajos ? PantallaInterior(titulo: TextosBrillo.t("brillo.atajos")) { [weak self] in self?.enAtajos = false } : nil
    }

    @ObservationIgnored private let sistema: any BrilloMac
    @ObservationIgnored private let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let acciones: AccionesUtilidades
    @ObservationIgnored private let preguntar: @MainActor (PreguntaUtilidad) -> Void
    @ObservationIgnored private var enMarcha = false

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(sistema: BrilloSistema(), permisos: entorno.permisos, acciones: entorno.acciones, preguntar: entorno.preguntar)
    }

    init(sistema: any BrilloMac, permisos: any ServicioPermisosUtilidad, acciones: AccionesUtilidades = AccionesUtilidades(),
         preguntar: @escaping @MainActor (PreguntaUtilidad) -> Void = { _ in }) {
        self.sistema = sistema
        self.permisos = permisos
        self.acciones = acciones
        self.preguntar = preguntar
    }

    var descripcion: String { TextosBrillo.t("brillo.descripcion") }

    /// El brillo real se puede pedir con dos atajos propios, sin abrir la barra.
    var accionesConAtajo: [AccionConAtajo] {
        [
            AccionConAtajo(clave: Self.accionSubir, nombre: TextosBrillo.t("brillo.accion.subir")),
            AccionConAtajo(clave: Self.accionBajar, nombre: TextosBrillo.t("brillo.accion.bajar")),
        ]
    }

    /// Lo que pasa ahora. Si hay una nota, en la fila de la lista manda la nota.
    var estado: String { nota ?? estadoBase }

    /// El estado sin la nota: la cabecera de la pantalla la lleva en su banda de aviso.
    var estadoBase: String {
        guard !pantallas.isEmpty else { return TextosBrillo.t("brillo.estado.sin-pantallas") }
        guard estaAtenuada else { return TextosBrillo.t("brillo.estado.normal") }
        if let comun = nivelComun { return TextosBrillo.t("brillo.estado.atenuado", Self.porcentaje(comun)) }
        let atenuadas = pantallas.count { nivel($0.id) < 0.999 }
        return TextosBrillo.t("brillo.estado.varias", atenuadas, pantallas.count)
    }

    var estaAtenuada: Bool { pantallas.contains { nivel($0.id) < 0.999 } }
    var tieneApple: Bool { pantallas.contains(where: \.esApple) }

    /// El nivel común si todas las pantallas están igual; `nil` si cada una tiene el suyo.
    var nivelComun: Double? {
        guard let primera = pantallas.first else { return nil }
        let valor = nivel(primera.id)
        return pantallas.allSatisfy { abs(nivel($0.id) - valor) < 0.0001 } ? valor : nil
    }

    /// La media de los niveles, para mover todas cuando están distintas.
    var promedio: Double {
        guard !pantallas.isEmpty else { return 1 }
        return pantallas.map { nivel($0.id) }.reduce(0, +) / Double(pantallas.count)
    }

    func nivel(_ id: CGDirectDisplayID) -> Double { niveles[id] ?? 1 }

    /// Todas y cada una cuando hay más de una pantalla; con una sola, esa pantalla.
    var objetivos: [Objetivo] {
        pantallas.count > 1 ? [.todas] + pantallas.map { .pantalla($0.id) } : pantallas.map { .pantalla($0.id) }
    }

    var objetivoVisible: Objetivo { objetivoNormalizado(seleccion) }

    static func porcentaje(_ nivel: Double) -> String {
        FormatoNumeros.porcentaje(nivel, decimales: 0...0)
    }

    /// Ajusta el nivel a un escalón del 5 % entre el 20 % y el 100 %.
    static func escalonar(_ nivel: Double) -> Double {
        guard nivel.isFinite else { return 1 }
        let pasos = (min(1, max(minimo, nivel)) * 20).rounded()
        return min(20, max(4, pasos)) / 20
    }

    // MARK: Vida

    func arrancar() {
        guard !enMarcha else { return }
        enMarcha = true
        pantallas = sistema.pantallas
        prepararNiveles()
        seleccion = objetivoNormalizado(seleccion)
        sistema.observarPantallas { [weak self] in self?.pantallasCambiadas($0) }
        acciones.cambioDeAlto()
    }

    func parar() {
        guard enMarcha else { return }
        enMarcha = false
        sistema.observarPantallas(nil)
        sistema.soltarTodas()
        pantallas = []
        niveles = [:]
        sinGamma = []
        seleccion = .todas
        nota = nil
        enAtajos = false
        acciones.cambioDeAlto()
    }

    func mirar(_ mirada: MiradaUtilidad) {
        enAtajos = false
        // La nota de un atajo pulsado con la barra cerrada se lee al abrirla, y al cerrarla ya no hace falta.
        if mirada == .nadie { nota = nil } else { refrescarPantallas() }
    }

    func pasada() {
        refrescarPantallas()
        repasar(.pasada)
    }

    private func pantallasCambiadas(_ cambio: CambioPantallas) {
        refrescarPantallas()
        switch cambio {
        case .disposicion: repasar(.disposicion)
        case .color: repasar(.color)
        case .seVaLaSesion: sistema.soltarTodas()
        case .vuelveLaSesion: pantallas.filter { nivel($0.id) < 1 }.forEach { poner($0, nivel($0.id)) }
        }
    }

    /// Si alguna ya no se puede atenuar, se dice: la cifra es siempre la luz que tiene.
    private func repasar(_ motivo: MotivoRepaso) {
        let perdidas = sistema.repasar(motivo)
        for pantalla in pantallas where perdidas.contains(pantalla.id) { sinAtenuar(pantalla) }
    }

    /// Una pantalla que se va pierde su nivel, y la que llega viene sin atenuar.
    func refrescarPantallas() {
        guard enMarcha else { return }
        let antes = pantallas.map(\.id)
        let nuevas = sistema.pantallas
        pantallas = nuevas
        prepararNiveles()
        seleccion = objetivoNormalizado(seleccion)
        if antes != nuevas.map(\.id) {
            nota = nil
            acciones.cambioDeAlto()
        }
    }

    private func prepararNiveles() {
        let ids = Set(pantallas.map(\.id))
        for id in niveles.keys where !ids.contains(id) {
            sistema.soltar(id)
            niveles[id] = nil
        }
        for pantalla in pantallas where niveles[pantalla.id] == nil { niveles[pantalla.id] = 1 }
        sinGamma.formIntersection(ids)
    }

    private func objetivoNormalizado(_ objetivo: Objetivo) -> Objetivo {
        if case let .pantalla(id) = objetivo, pantallas.contains(where: { $0.id == id }) { return objetivo }
        if pantallas.count > 1 { return .todas }
        if let primera = pantallas.first { return .pantalla(primera.id) }
        return .todas
    }

    // MARK: Atenuar

    func atenuarTodas(a nivel: Double) {
        for pantalla in pantallas { aplicar(pantalla, Self.escalonar(nivel)) }
    }

    func atenuar(_ id: CGDirectDisplayID, a nivel: Double) {
        guard let pantalla = pantallas.first(where: { $0.id == id }) else { return }
        aplicar(pantalla, Self.escalonar(nivel))
    }

    func restablecerTodas() { atenuarTodas(a: 1) }

    /// Al arrastrar llegan muchos avisos del mismo escalón.
    private func aplicar(_ pantalla: PantallaBrillo, _ nuevo: Double) {
        guard nuevo != nivel(pantalla.id) || sinGamma.contains(pantalla.id) else { return }
        poner(pantalla, nuevo)
    }

    private func poner(_ pantalla: PantallaBrillo, _ nivel: Double) {
        guard sistema.atenuar(pantalla.id, a: nivel) else { return sinAtenuar(pantalla) }
        niveles[pantalla.id] = nivel
        sinGamma.remove(pantalla.id)
        if sinGamma.isEmpty { nota = nil }
    }

    private func sinAtenuar(_ pantalla: PantallaBrillo) {
        niveles[pantalla.id] = 1
        sinGamma.insert(pantalla.id)
        nota = TextosBrillo.t("brillo.nota.fallo", pantalla.nombre)
    }

    // MARK: Selección y teclado

    func seleccionar(_ objetivo: Objetivo) { seleccion = objetivoNormalizado(objetivo) }

    /// Elige todas o una pantalla por su número: 1 es todas y 2, 3… cada pantalla; con una sola, 1 es esa pantalla.
    @discardableResult
    func elegirPorNumero(_ numero: Int) -> Bool {
        let lista = objetivos
        let indice = numero - 1
        guard lista.indices.contains(indice) else { return false }
        seleccion = lista[indice]
        return true
    }

    func ajustarSeleccion(_ pasos: Int) {
        let objetivo = objetivoVisible
        let base: Double
        switch objetivo {
        case .todas: base = nivelComun ?? promedio
        case let .pantalla(id): base = nivel(id)
        }
        let nuevo = base + Double(pasos) * Self.paso
        switch objetivo {
        case .todas: atenuarTodas(a: nuevo)
        case let .pantalla(id): atenuar(id, a: nuevo)
        }
    }

    func restablecerSeleccion() {
        switch objetivoVisible {
        case .todas: restablecerTodas()
        case let .pantalla(id): atenuar(id, a: 1)
        }
    }

    /// Flechas: suben o bajan la luz de lo elegido. Números: eligen todas o una pantalla. 0: restablece.
    /// Con ⌘, las flechas mandan las teclas de brillo del sistema.
    func tecla(_ tecla: TeclaUtilidad) -> Bool {
        guard enMarcha else { return false }
        if tecla.comando {
            switch tecla.clase {
            case .arriba: pedirBrilloReal(.subir); return true
            case .abajo: pedirBrilloReal(.bajar); return true
            default: return false
            }
        }
        switch tecla.clase {
        case .arriba: ajustarSeleccion(1); return true
        case .abajo: ajustarSeleccion(-1); return true
        case let .letra(letra):
            if let numero = Int(letra), (1...9).contains(numero) { return elegirPorNumero(numero) }
            switch letra {
            case "+", "=": ajustarSeleccion(1); return true
            case "-", "−": ajustarSeleccion(-1); return true
            case "0": restablecerSeleccion(); return true
            default: return false
            }
        default: return false
        }
    }

    // MARK: Brillo real de las pantallas de Apple

    /// Los atajos de las acciones, sin abrir la barra. Si no se puede, la nota queda para cuando se mire.
    func hacer(_ accion: String) {
        switch accion {
        case Self.accionSubir: brilloReal(.subir)
        case Self.accionBajar: brilloReal(.bajar)
        default: break
        }
    }

    /// Desde el panel. La primera vez dice para qué es el permiso, antes de que macOS lo pida.
    func pedirBrilloReal(_ direccion: DireccionBrillo) {
        guard tieneApple, permisos.estado(.accesibilidad) != .concedido else { return brilloReal(direccion) }
        preguntar(PreguntaUtilidad(titulo: TextosBrillo.t("brillo.permiso.titulo"), texto: TextosBrillo.t("brillo.permiso.motivo"),
                                   boton: TextosUtilidades.t("utilidades.permiso.dar"), destructiva: false) { [permisos] in
            permisos.pedir(.accesibilidad)
        })
    }

    /// La tecla no lleva pantalla: a cuál va lo decide macOS, igual que con el teclado.
    private func brilloReal(_ direccion: DireccionBrillo) {
        if !tieneApple {
            nota = TextosBrillo.t("brillo.nota.sin-apple")
        } else if permisos.estado(.accesibilidad) != .concedido {
            nota = TextosBrillo.t("brillo.nota.permiso")
        } else {
            nota = sistema.teclaDeBrillo(direccion) ? nil : TextosBrillo.t("brillo.nota.tecla")
        }
    }

    // MARK: Lo que ve la barra

    func mando() -> AnyView? { pantallas.isEmpty ? nil : AnyView(MandoBrillo(utilidad: self)) }
    func pantalla() -> AnyView { AnyView(VistaBrillo(utilidad: self)) }
}

enum TextosBrillo: TextosDeUtilidad {
    static let tabla = "UtilidadBrillo"
}
