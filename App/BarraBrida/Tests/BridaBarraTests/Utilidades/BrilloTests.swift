import CoreGraphics
import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

/// Una pantalla que obedece lo que se le pide y apunta lo que le llega.
@MainActor
final class BrilloFalso: BrilloMac {
    var pantallas: [PantallaBrillo]
    var atenuadas: [CGDirectDisplayID: Double] = [:]
    var soltadas: [CGDirectDisplayID] = []
    var vecesSoltarTodas = 0
    var rechaza: Set<CGDirectDisplayID> = []
    var aceptaTecla = true
    var teclas: [DireccionBrillo] = []
    var perdidas: Set<CGDirectDisplayID> = []
    var repasos: [MotivoRepaso] = []
    var alCambiar: (@MainActor (CambioPantallas) -> Void)?
    var observando: Bool { alCambiar != nil }

    init(_ pantallas: [PantallaBrillo]) { self.pantallas = pantallas }

    func observarPantallas(_ alCambiar: (@MainActor (CambioPantallas) -> Void)?) { self.alCambiar = alCambiar }

    func repasar(_ motivo: MotivoRepaso) -> Set<CGDirectDisplayID> {
        repasos.append(motivo)
        perdidas.forEach { atenuadas[$0] = nil }
        return perdidas
    }

    func atenuar(_ pantalla: CGDirectDisplayID, a nivel: Double) -> Bool {
        if rechaza.contains(pantalla) { return false }
        atenuadas[pantalla] = nivel < 1 ? nivel : nil
        return true
    }

    func soltar(_ pantalla: CGDirectDisplayID) {
        soltadas.append(pantalla)
        atenuadas[pantalla] = nil
    }

    func soltarTodas() {
        vecesSoltarTodas += 1
        for id in Array(atenuadas.keys) { soltadas.append(id) }
        atenuadas = [:]
    }

    func teclaDeBrillo(_ direccion: DireccionBrillo) -> Bool {
        teclas.append(direccion)
        return aceptaTecla
    }

    func cambiarPantallas(_ nuevas: [PantallaBrillo]) {
        pantallas = nuevas
        alCambiar?(.disposicion)
    }
}

@Suite("Brillo", .estadoDePruebaPropio)
@MainActor
struct BrilloTests {
    static let aorus = PantallaBrillo(id: 3, nombre: "AORUS FI32U", esApple: false, esIntegrada: false)
    static let studio = PantallaBrillo(id: 5, nombre: "Studio Display", esApple: true, esIntegrada: false)
    static let integrada = PantallaBrillo(id: 1, nombre: "Pantalla integrada", esApple: true, esIntegrada: true)

    private func conDos() -> (UtilidadBrillo, BrilloFalso, PermisosFalsos) {
        let sistema = BrilloFalso([Self.aorus, Self.studio])
        let permisos = PermisosFalsos()
        let utilidad = UtilidadBrillo(sistema: sistema, permisos: permisos)
        return (utilidad, sistema, permisos)
    }

    @Test("De fábrica no hay nada atenuado ni observadores, y atenuar no necesita ningún permiso")
    func deFabrica() {
        let sistema = BrilloFalso([Self.aorus, Self.studio])
        let utilidad = UtilidadBrillo(sistema: sistema, permisos: PermisosFalsos())
        #expect(utilidad.permiso == nil)
        #expect(!sistema.observando && sistema.atenuadas.isEmpty)
        #expect(utilidad.pantallas.isEmpty)
        #expect(utilidad.estado == TextosBrillo.t("brillo.estado.sin-pantallas"))
        #expect(utilidad.mando() == nil)
        #expect(!utilidad.tecla(TeclaUtilidad(.arriba)))
    }

    @Test("Encender mira las pantallas y no atenúa nada hasta que se pide")
    func encender() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        #expect(utilidad.pantallas == [Self.aorus, Self.studio])
        #expect(utilidad.estadoBase == TextosBrillo.t("brillo.estado.normal"))
        #expect(utilidad.nivel(3) == 1 && utilidad.nivel(5) == 1)
        #expect(sistema.atenuadas.isEmpty)
        #expect(sistema.observando)
        #expect(utilidad.objetivos == [UtilidadBrillo.Objetivo.todas, .pantalla(3), .pantalla(5)])
        #expect(utilidad.objetivoVisible == .todas)
        #expect(utilidad.mando() != nil)
        utilidad.arrancar()
        #expect(utilidad.pantallas.count == 2)
        #expect(sistema.vecesSoltarTodas == 0)
    }

    @Test("Atenuar todas aplica a cada pantalla y el nivel se escalona al 5 %")
    func atenuarTodas() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        utilidad.atenuarTodas(a: 0.61)
        #expect(sistema.atenuadas == [3: 0.6, 5: 0.6])
        #expect(utilidad.nivelComun == 0.6)
        #expect(utilidad.estadoBase == TextosBrillo.t("brillo.estado.atenuado", UtilidadBrillo.porcentaje(0.6)))
        #expect(utilidad.estaAtenuada)

        utilidad.atenuar(3, a: 0.45)
        #expect(abs((sistema.atenuadas[3] ?? 0) - 0.45) < 0.0001 && sistema.atenuadas[5] == 0.6)
        #expect(utilidad.nivelComun == nil)
        #expect(abs(utilidad.promedio - 0.525) < 0.0001)
        #expect(utilidad.estadoBase == TextosBrillo.t("brillo.estado.varias", 2, 2))

        utilidad.restablecerTodas()
        #expect(sistema.atenuadas.isEmpty)
        #expect(utilidad.estadoBase == TextosBrillo.t("brillo.estado.normal"))
    }

    @Test("Atenuar una no toca las demás y restablecer devuelve solo la suya")
    func atenuarUna() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        utilidad.atenuar(5, a: 0.5)
        #expect(sistema.atenuadas == [5: 0.5])
        #expect(utilidad.nivel(3) == 1 && utilidad.nivel(5) == 0.5)
        utilidad.atenuar(5, a: 1)
        #expect(sistema.atenuadas.isEmpty)
        #expect(utilidad.nivel(5) == 1)
        #expect(utilidad.estadoBase == TextosBrillo.t("brillo.estado.normal"))
    }

    @Test("El escalón nunca baja del 20 % ni pasa del 100 %")
    func escalones() {
        #expect(UtilidadBrillo.escalonar(0.1) == UtilidadBrillo.minimo)
        #expect(UtilidadBrillo.escalonar(0.2) == UtilidadBrillo.minimo)
        #expect(abs(UtilidadBrillo.escalonar(0.3) - 0.3) < 0.0001)
        #expect(abs(UtilidadBrillo.escalonar(0.73) - 0.75) < 0.0001)
        #expect(UtilidadBrillo.escalonar(0.98) == 1)
        #expect(UtilidadBrillo.escalonar(1.4) == 1)
        #expect(UtilidadBrillo.escalonar(.nan) == 1)
    }

    @Test("Parar suelta todas las pantallas, quita el observador y olvida el estado")
    func parar() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        utilidad.atenuarTodas(a: 0.5)
        utilidad.parar()
        #expect(sistema.vecesSoltarTodas == 1)
        #expect(sistema.atenuadas.isEmpty)
        #expect(!sistema.observando)
        #expect(utilidad.pantallas.isEmpty && utilidad.estado == TextosBrillo.t("brillo.estado.sin-pantallas"))
        #expect(utilidad.nivel(3) == 1 && utilidad.nota == nil)
        #expect(!utilidad.tecla(TeclaUtilidad(.letra("1"))))
        #expect(utilidad.mando() == nil)
        utilidad.parar()
        #expect(sistema.vecesSoltarTodas == 1)
    }

    @Test("Un cambio de pantallas suelta la que se va y deja la nueva sin atenuar")
    func cambioDePantallas() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        utilidad.atenuarTodas(a: 0.6)
        utilidad.seleccionar(.pantalla(5))
        sistema.cambiarPantallas([Self.aorus, Self.integrada])
        #expect(sistema.atenuadas == [3: 0.6])
        #expect(sistema.soltadas.contains(5))
        #expect(utilidad.nivel(1) == 1 && utilidad.nivel(3) == 0.6)
        #expect(utilidad.pantallas == [Self.aorus, Self.integrada])
        #expect(utilidad.objetivoVisible == .todas)
        #expect(utilidad.estadoBase == TextosBrillo.t("brillo.estado.varias", 1, 2))
        #expect(utilidad.nota == nil)

        sistema.cambiarPantallas([Self.aorus])
        #expect(utilidad.objetivoVisible == .pantalla(3))
        #expect(utilidad.objetivos == [UtilidadBrillo.Objetivo.pantalla(3)])
    }

    @Test("El teclado sube y baja la luz, elige por número y restablece con 0; lo ajeno no lo toca")
    func teclado() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        utilidad.atenuarTodas(a: 0.5)
        #expect(utilidad.tecla(TeclaUtilidad(.arriba)))
        #expect(abs(utilidad.nivel(3) - 0.55) < 0.0001 && abs(utilidad.nivel(5) - 0.55) < 0.0001)
        #expect(utilidad.tecla(TeclaUtilidad(.abajo)))
        #expect(abs(utilidad.nivel(3) - 0.5) < 0.0001)
        #expect(utilidad.tecla(TeclaUtilidad(.letra("+"))))
        #expect(abs(utilidad.nivel(3) - 0.55) < 0.0001)
        #expect(utilidad.tecla(TeclaUtilidad(.letra("="))))
        #expect(abs(utilidad.nivel(3) - 0.6) < 0.0001)
        #expect(utilidad.tecla(TeclaUtilidad(.letra("-"))))
        #expect(abs(utilidad.nivel(3) - 0.55) < 0.0001)
        #expect(utilidad.tecla(TeclaUtilidad(.letra("−"))))
        #expect(abs(utilidad.nivel(3) - 0.5) < 0.0001)
        #expect(!utilidad.tecla(TeclaUtilidad(.retorno)))
        #expect(!utilidad.tecla(TeclaUtilidad(.borrar)))
        #expect(!utilidad.tecla(TeclaUtilidad(.letra("x"))))
        #expect(!utilidad.tecla(TeclaUtilidad(.otra)))
        #expect(!utilidad.tecla(TeclaUtilidad(.letra("4"))))
        #expect(sistema.teclas.isEmpty)

        utilidad.atenuar(5, a: 0.4)
        #expect(utilidad.tecla(TeclaUtilidad(.letra("2"))))
        #expect(utilidad.objetivoVisible == .pantalla(3))
        #expect(utilidad.tecla(TeclaUtilidad(.letra("3"))))
        #expect(utilidad.objetivoVisible == .pantalla(5))
        #expect(utilidad.tecla(TeclaUtilidad(.letra("0"))))
        #expect(utilidad.nivel(5) == 1 && abs(utilidad.nivel(3) - 0.5) < 0.0001)
        #expect(utilidad.tecla(TeclaUtilidad(.letra("1"))))
        #expect(utilidad.objetivoVisible == .todas)
        #expect(utilidad.tecla(TeclaUtilidad(.letra("0"))))
        #expect(!utilidad.estaAtenuada)

        let soloAorus = BrilloFalso([Self.aorus])
        let una = UtilidadBrillo(sistema: soloAorus, permisos: PermisosFalsos())
        una.arrancar()
        #expect(una.objetivoVisible == .pantalla(3))
        #expect(una.tecla(TeclaUtilidad(.letra("1"))))
        #expect(!una.tecla(TeclaUtilidad(.letra("2"))))
    }

    @Test("Con ⌘ las flechas mandan la tecla de brillo, sea cual sea la pantalla elegida: a cuál va lo decide macOS")
    func brilloReal() {
        let (utilidad, sistema, permisos) = conDos()
        utilidad.arrancar()
        utilidad.seleccionar(.pantalla(3))
        #expect(utilidad.tecla(TeclaUtilidad(.arriba, comando: true)))
        #expect(utilidad.tecla(TeclaUtilidad(.abajo, comando: true)))
        #expect(sistema.teclas == [.subir, .bajar] && utilidad.nota == nil)

        sistema.aceptaTecla = false
        utilidad.pedirBrilloReal(.subir)
        #expect(utilidad.nota == TextosBrillo.t("brillo.nota.tecla"))

        permisos.estados[.accesibilidad] = .falta
        let teclas = sistema.teclas.count
        utilidad.hacer(UtilidadBrillo.accionSubir)
        #expect(utilidad.nota == TextosBrillo.t("brillo.nota.permiso") && sistema.teclas.count == teclas)
        #expect(permisos.pedidos.isEmpty, "un atajo no hace salir el aviso de macOS por su cuenta")
        utilidad.mirar(.fila)
        #expect(utilidad.nota != nil, "se lee al abrir la barra")
        utilidad.mirar(.nadie)
        #expect(utilidad.nota == nil)

        let sinApple = BrilloFalso([Self.aorus])
        let una = UtilidadBrillo(sistema: sinApple, permisos: permisos)
        una.arrancar()
        una.pedirBrilloReal(.subir)
        #expect(una.nota == TextosBrillo.t("brillo.nota.sin-apple") && sinApple.teclas.isEmpty)
    }

    @Test("Las teclas de brillo real son dos acciones con atajo y se pueden pedir sin abrir la barra")
    func acciones() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        let acciones = utilidad.accionesConAtajo
        #expect(acciones.map(\.clave) == [UtilidadBrillo.accionSubir, UtilidadBrillo.accionBajar])
        #expect(acciones.allSatisfy { $0.deFabrica == nil && !$0.nombre.isEmpty })
        utilidad.hacer(UtilidadBrillo.accionSubir)
        utilidad.hacer(UtilidadBrillo.accionBajar)
        utilidad.hacer("no-existe")
        #expect(sistema.teclas == [.subir, .bajar])
        #expect(utilidad.nota == nil)
        utilidad.enAtajos = true
        utilidad.mirar(.pantalla)
        #expect(!utilidad.enAtajos)
    }

    @Test("Sin Accesibilidad se enciende y atenúa; el permiso se explica al mover el brillo real")
    func permisoAlUsarlo() {
        let carpeta = CarpetaDePrueba()
        let permisos = PermisosFalsos()
        permisos.estados[.accesibilidad] = .falta
        let sistema = BrilloFalso([Self.integrada])
        let almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: AjustesEnMemoria(), permisos: permisos, atajos: AtajosFalsos()) { id, entorno in
            id == .brillo ? UtilidadBrillo(sistema: sistema, permisos: permisos, preguntar: entorno.preguntar) : nil
        }
        almacen.arrancar()
        almacen.pedirEncender(.brillo)
        #expect(almacen.encendidas.map(\.id) == [.brillo] && almacen.pregunta == nil)
        #expect(almacen.encendidas.allSatisfy { almacen.faltaPermiso($0) == nil }, "la fila conserva su mando")
        almacen.enUtilidades = true
        almacen.ir(a: .utilidad(.brillo))
        #expect(almacen.tecla(TeclaUtilidad(.abajo)) && sistema.atenuadas[1] == 0.95)

        #expect(almacen.tecla(TeclaUtilidad(.arriba, comando: true)))
        #expect(almacen.pregunta?.texto == TextosBrillo.t("brillo.permiso.motivo") && permisos.pedidos.isEmpty)
        almacen.contestar(false)
        #expect(permisos.pedidos.isEmpty)
        _ = almacen.tecla(TeclaUtilidad(.arriba, comando: true))
        almacen.contestar(true)
        #expect(permisos.pedidos == [.accesibilidad] && sistema.teclas.isEmpty)
    }

    @Test("La cifra es siempre la luz que hay: si tras un cambio ya no se puede atenuar, vuelve al 100 % y se dice")
    func repasoQuePierde() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        utilidad.atenuarTodas(a: 0.5)
        sistema.alCambiar?(.color)
        utilidad.pasada()
        #expect(sistema.repasos == [.color, .pasada] && utilidad.nivel(3) == 0.5)
        sistema.perdidas = [3]
        sistema.alCambiar?(.disposicion)
        #expect(utilidad.nivel(3) == 1 && utilidad.nivel(5) == 0.5 && utilidad.sinGamma == [3])
        #expect(utilidad.nota == TextosBrillo.t("brillo.nota.fallo", Self.aorus.nombre))
    }

    @Test("Con otra cuenta delante no queda nada atenuado, y al volver sí")
    func otraSesion() {
        let (utilidad, sistema, _) = conDos()
        utilidad.arrancar()
        utilidad.atenuar(5, a: 0.5)
        sistema.alCambiar?(.seVaLaSesion)
        #expect(sistema.atenuadas.isEmpty)
        sistema.alCambiar?(.vuelveLaSesion)
        #expect(sistema.atenuadas == [5: 0.5])
    }

    @Test("Si macOS no deja atenuar, la pantalla queda al 100 %, se avisa y no se dice que está atenuada")
    func falloGamma() {
        let (utilidad, sistema, _) = conDos()
        sistema.rechaza = [3]
        utilidad.arrancar()
        utilidad.atenuarTodas(a: 0.6)
        #expect(sistema.atenuadas == [5: 0.6])
        #expect(utilidad.nivel(3) == 1 && utilidad.nivel(5) == 0.6)
        #expect(utilidad.sinGamma == [3])
        #expect(utilidad.nota == TextosBrillo.t("brillo.nota.fallo", Self.aorus.nombre))
        #expect(utilidad.estado == utilidad.nota)
        #expect(utilidad.estadoBase != utilidad.nota)

        sistema.rechaza = []
        utilidad.atenuar(3, a: 0.5)
        #expect(utilidad.sinGamma.isEmpty && utilidad.nota == nil && utilidad.nivel(3) == 0.5)
        #expect(utilidad.estado == utilidad.estadoBase)
    }

    @Test("El estado se lee en los tres idiomas y cada hueco recibe su dato")
    func idiomas() {
        for codigo in ["es", "en", "zh-Hans"] {
            let locale = Locale(identifier: codigo)
            let numero = FormatoNumeros.porcentaje(0.6, decimales: 0...0, locale: locale)
            let atenuado = TextosBrillo.t("brillo.estado.atenuado", numero, locale: locale)
            #expect(atenuado.contains("60") && !atenuado.contains("%@"))
            let varias = TextosBrillo.t("brillo.estado.varias", 1, 2, locale: locale)
            #expect(varias.contains("1") && varias.contains("2") && !varias.contains("%@"))
            let fallo = TextosBrillo.t("brillo.nota.fallo", Self.aorus.nombre, locale: locale)
            #expect(fallo.contains(Self.aorus.nombre) && !fallo.contains("%@"))
        }
        let textos = ["es", "en", "zh-Hans"].map { TextosBrillo.t("brillo.descripcion", locale: Locale(identifier: $0)) }
        #expect(Set(textos).count == 3)
        #expect(textos.allSatisfy { $0 != "brillo.descripcion" && !$0.isEmpty })
    }
}
