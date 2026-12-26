import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import BarraBrida

@Suite("Encender, apagar y ordenar utilidades", .estadoDePruebaPropio)
@MainActor
struct BaseUtilidadesTests {
    @MainActor
    final class Falsa: UtilidadBarra {
        let id: IdUtilidadBarra
        let carpeta: URL
        var pasos: [String] = []
        var miradas: [MiradaUtilidad] = []
        var perdida: String?
        var permiso: PermisoUtilidad?
        var motivoPermiso: String? { permiso == nil ? nil : "Para probar" }
        var atajoDeFabrica: AtajoGlobal?
        var accionesConAtajo: [AccionConAtajo] = []
        func hacer(_ accion: String) { pasos.append("hacer \(accion)") }
        let descripcion = "Prueba"
        let estado = "Bien"
        init(_ id: IdUtilidadBarra, _ entorno: EntornoUtilidad) { self.id = id; carpeta = entorno.carpeta }
        func arrancar() {
            pasos.append("arrancar")
            try? FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            try? Data("algo".utf8).write(to: carpeta.appendingPathComponent("dato"))
        }
        func parar() { pasos.append("parar") }
        func mirar(_ mirada: MiradaUtilidad) { miradas.append(mirada) }
        func pasada() { pasos.append("pasada") }
        func pantalla() -> AnyView { AnyView(EmptyView()) }
    }

    private let carpeta = CarpetaDePrueba()
    private let archivo = AjustesEnMemoria()
    private let permisos = PermisosFalsos()
    private let atajos = AtajosFalsos()

    private func almacen(_ preparar: @escaping (Falsa) -> Void = { _ in }) -> AlmacenUtilidades {
        AlmacenUtilidades(carpeta: carpeta.url, archivo: archivo, permisos: permisos, atajos: atajos) { id, entorno in
            guard [.monitor, .portapapeles, .mantenerActivo].contains(id) else { return nil }
            let falsa = Falsa(id, entorno)
            preparar(falsa)
            return falsa
        }
    }

    private func falsa(_ almacen: AlmacenUtilidades, _ id: IdUtilidadBarra) -> Falsa { almacen.utilidad(id) as! Falsa }

    @Test("De fábrica todo está apagado y nada se pone en marcha, aunque la barra trabaje y se mire")
    func todoApagado() {
        let almacen = almacen { $0.atajoDeFabrica = AtajoGlobal(tecla: 9, modificadores: .comando, etiqueta: "V") }
        almacen.arrancar()
        almacen.pasada()
        almacen.enUtilidades = true
        almacen.panel(abierto: true)
        almacen.cerrar()
        #expect(almacen.encendidas.isEmpty)
        #expect(almacen.disponibles.allSatisfy { ($0 as! Falsa).pasos.isEmpty && ($0 as! Falsa).miradas.isEmpty })
        #expect(atajos.registrados.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: carpeta.url.path), "sin encender nada no se escribe nada")
        #expect(almacen.pantallaVisible == .elegir)
    }

    @Test("Una utilidad sin construir no sale en ninguna parte")
    func sinConstruir() {
        let almacen = almacen()
        #expect(almacen.apagadas.map(\.id) == [.monitor, .portapapeles, .mantenerActivo])
        almacen.pedirEncender(.sonido)
        #expect(almacen.encendidas.isEmpty)
    }

    @Test("Apagar para, borra su carpeta y suelta el atajo")
    func apagarBorra() {
        let almacen = almacen { $0.atajoDeFabrica = AtajoGlobal(tecla: 9, modificadores: [.control, .comando], etiqueta: "V") }
        almacen.arrancar()
        almacen.encender(.portapapeles)
        let suya = falsa(almacen, .portapapeles)
        #expect(atajos[.portapapeles]?.texto == "⌃⌘V")
        #expect(FileManager.default.fileExists(atPath: suya.carpeta.path))
        almacen.pedirApagar(.portapapeles)
        #expect(suya.pasos == ["arrancar", "parar"])
        #expect(!FileManager.default.fileExists(atPath: suya.carpeta.path))
        #expect(atajos.registrados.isEmpty)
        #expect(archivo.guardados.orden.isEmpty && archivo.guardados.atajos.isEmpty)
    }

    @Test("Sin ajustes que leer, una utilidad con algo guardado sigue encendida: su historial no se queda escondido ni se borra")
    func ajustesPerdidos() {
        almacen().encender(.portapapeles)
        archivo.ilegible = true
        let otro = almacen()
        otro.arrancar()
        #expect(otro.encendidas.map(\.id) == [.portapapeles])
        let suya = falsa(otro, .portapapeles)
        #expect(FileManager.default.fileExists(atPath: suya.carpeta.appendingPathComponent("dato").path))
    }

    @Test("Lo que no se pudo borrar al apagarla se borra la próxima vez")
    func restos() throws {
        let resto = carpeta.url.appendingPathComponent("portapapeles", isDirectory: true)
        try FileManager.default.createDirectory(at: resto, withIntermediateDirectories: true)
        almacen().arrancar()
        #expect(!FileManager.default.fileExists(atPath: resto.path))
    }

    @Test("Si se pierde algo guardado, primero se dice y se puede decir que no")
    func apagarPregunta() {
        let almacen = almacen { $0.perdida = "Se borran 3 copias" }
        almacen.encender(.portapapeles)
        almacen.pedirApagar(.portapapeles)
        #expect(almacen.pregunta?.texto == "Se borran 3 copias")
        #expect(almacen.pregunta?.destructiva == true)
        almacen.contestar(false)
        #expect(almacen.encendidas.count == 1 && almacen.pregunta == nil)
        almacen.pedirApagar(.portapapeles)
        almacen.contestar(true)
        #expect(almacen.encendidas.isEmpty)
    }

    @Test("Al apagar una desde su pantalla se vuelve a la lista o, si era la última, a elegir")
    func apagarDesdeSuPantalla() {
        let almacen = almacen()
        almacen.encender(.monitor)
        almacen.encender(.mantenerActivo)
        almacen.ir(a: .utilidad(.monitor))
        almacen.pedirApagar(.monitor)
        #expect(almacen.pantallaVisible == .lista)
        almacen.ir(a: .utilidad(.mantenerActivo))
        almacen.pedirApagar(.mantenerActivo)
        #expect(almacen.pantallaVisible == .elegir)
    }

    @Test("Cerrar la barra suelta todo sin borrar nada, y al volver sigue encendida")
    func cerrarLaBarra() {
        let primero = almacen()
        primero.arrancar()
        primero.encender(.monitor)
        primero.cerrar()
        #expect(falsa(primero, .monitor).pasos == ["arrancar", "parar"])
        #expect(FileManager.default.fileExists(atPath: falsa(primero, .monitor).carpeta.path))
        let segundo = almacen()
        segundo.arrancar()
        #expect(falsa(segundo, .monitor).pasos == ["arrancar"])
    }

    @Test("El permiso se explica antes de pedirlo, y si se dice que no, ni se pide ni se enciende")
    func permiso() {
        permisos.estados[.pegarDesdeOtras] = .sinPedir
        let almacen = almacen { if $0.id == .portapapeles { $0.permiso = .pegarDesdeOtras } }
        almacen.pedirEncender(.portapapeles)
        #expect(almacen.pregunta?.texto == "Para probar" && permisos.pedidos.isEmpty)
        almacen.contestar(false)
        #expect(almacen.encendidas.isEmpty && permisos.pedidos.isEmpty)
        almacen.pedirEncender(.portapapeles)
        almacen.contestar(true)
        #expect(almacen.encendidas.count == 1 && permisos.pedidos == [.pegarDesdeOtras])
        #expect(almacen.faltaPermiso(falsa(almacen, .portapapeles)) == .pegarDesdeOtras)
        almacen.pedirEncender(.monitor)
        #expect(almacen.encendidas.count == 2, "sin permiso que pedir se enciende a la primera")
    }

    @Test("Se ordenan y se ocultan, y ocultar no apaga")
    func orden() {
        let almacen = almacen()
        for id in [IdUtilidadBarra.monitor, .portapapeles, .mantenerActivo] { almacen.encender(id) }
        almacen.mover(.mantenerActivo, haciaArriba: true)
        almacen.mover(.monitor, haciaArriba: true)
        #expect(almacen.encendidas.map(\.id) == [.monitor, .mantenerActivo, .portapapeles])
        almacen.ocultar(.monitor, true)
        #expect(almacen.enElPanel.map(\.id) == [.mantenerActivo, .portapapeles])
        #expect(!falsa(almacen, .monitor).pasos.contains("parar"))
        #expect(archivo.guardados.encendidas == [.monitor, .mantenerActivo, .portapapeles])
    }

    @Test("Cada utilidad sabe si la miran: su fila, su pantalla o nadie")
    func miradas() {
        let almacen = almacen()
        almacen.encender(.monitor)
        almacen.encender(.portapapeles)
        let monitor = falsa(almacen, .monitor)
        almacen.panel(abierto: true)
        #expect(monitor.miradas.isEmpty, "el panel está abierto, pero en «Modelos»")
        almacen.enUtilidades = true
        almacen.ir(a: .utilidad(.monitor))
        almacen.ir(a: .utilidad(.portapapeles))
        almacen.ir(a: .lista)
        almacen.ocultar(.monitor, true)
        almacen.panel(abierto: false)
        #expect(monitor.miradas == [.fila, .pantalla, .nadie, .fila, .nadie])
    }

    @Test("Un atajo repetido o sin ⌘, ⌃ ni ⌥ no se acepta y el de antes sigue")
    func atajosQueNoValen() {
        let almacen = almacen { if $0.id == .portapapeles { $0.atajoDeFabrica = AtajoGlobal(tecla: 9, modificadores: [.control, .comando], etiqueta: "V") } }
        almacen.encender(.portapapeles)
        almacen.encender(.monitor)
        almacen.elegirAtajo(ClaveAtajo(.monitor))
        almacen.atajoPulsado(AtajoGlobal(tecla: 9, modificadores: .mayusculas, caracter: "v"))
        #expect(almacen.fallo?.id == .monitor && almacen.eligiendoAtajo)
        almacen.atajoPulsado(AtajoGlobal(tecla: 9, modificadores: [.control, .comando], caracter: "v"))
        #expect(almacen.fallo?.texto.contains(IdUtilidadBarra.portapapeles.nombre) == true)
        almacen.atajoPulsado(AtajoGlobal(tecla: 46, modificadores: [.control, .comando], caracter: "m"))
        #expect(atajos[.monitor]?.texto == "⌃⌘M" && !almacen.eligiendoAtajo && almacen.fallo == nil)
        atajos.acepta = false
        almacen.elegirAtajo(ClaveAtajo(.monitor))
        almacen.atajoPulsado(AtajoGlobal(tecla: 0, modificadores: .comando, caracter: "a"))
        #expect(almacen.ajustes.atajo(.monitor)?.texto == "⌃⌘M")
        #expect(AtajoGlobal(tecla: 122, modificadores: .comando, caracter: "\u{F704}")?.texto == "⌘F1")
        #expect(AtajoGlobal(tecla: 115, modificadores: .comando, caracter: "\u{F729}") == nil, "una tecla que no se sabe escribir")
    }

    @Test("Las acciones de una utilidad tienen su atajo: se hacen sin abrir el panel y se sueltan al apagarla")
    func atajosDeAcciones() {
        let v = AtajoGlobal(tecla: 9, modificadores: [.control, .opcion], etiqueta: "V")
        let b = AtajoGlobal(tecla: 11, modificadores: [.control, .opcion], etiqueta: "B")
        let almacen = almacen {
            if $0.id == .portapapeles { $0.atajoDeFabrica = v }
            if $0.id == .monitor { $0.accionesConAtajo = [.init(clave: "una", nombre: "Una", deFabrica: v), .init(clave: "otra", nombre: "Otra", deFabrica: b)] }
        }
        almacen.encender(.portapapeles)
        almacen.encender(.monitor)
        #expect(atajos.registrados[ClaveAtajo(.monitor, "una")] == nil, "el de fábrica no le quita el suyo a otra")
        #expect(atajos.registrados[ClaveAtajo(.monitor, "otra")] == b)
        atajos.alPulsar?(ClaveAtajo(.monitor, "otra"))
        #expect(falsa(almacen, .monitor).pasos.last == "hacer otra" && almacen.pantalla == .lista && !almacen.enUtilidades)
        almacen.elegirAtajo(ClaveAtajo(.portapapeles))
        almacen.atajoPulsado(b)
        #expect(almacen.fallo?.texto.contains("Otra") == true)
        almacen.pedirApagar(.monitor)
        #expect(atajos.registrados.keys.map(\.id) == [.portapapeles] && archivo.guardados.atajos.keys.sorted() == ["portapapeles"])
    }

    @Test("El atajo abre su pantalla y, si ya está delante, cierra el panel")
    func atajoAbreYCierra() {
        var cierres = 0, aperturas = 0
        let almacen = AlmacenUtilidades(carpeta: carpeta.url, archivo: archivo, permisos: permisos, atajos: atajos,
                                        acciones: AccionesUtilidades(cerrar: { _ in cierres += 1 })) { id, entorno in
            id == .portapapeles ? Falsa(id, entorno) : nil
        }
        almacen.encender(.portapapeles)
        almacen.alPedirPanel = { aperturas += 1; almacen.panel(abierto: true) }
        atajos.alPulsar?(ClaveAtajo(.portapapeles))
        #expect(almacen.pantallaVisible == .utilidad(.portapapeles) && almacen.enUtilidades && aperturas == 1)
        atajos.alPulsar?(ClaveAtajo(.portapapeles))
        #expect(cierres == 1 && aperturas == 1)
        atajos.alPulsar?(ClaveAtajo(.monitor))
        #expect(aperturas == 1, "una apagada no hace nada")
    }

    @Test("Escape deshace lo que esté a medias antes de cerrar el panel")
    func escape() {
        let almacen = almacen { $0.perdida = "Algo" }
        almacen.encender(.monitor)
        #expect(!almacen.escape())
        almacen.elegirAtajo(ClaveAtajo(.monitor))
        #expect(almacen.escape() && !almacen.eligiendoAtajo)
        almacen.pedirApagar(.monitor)
        #expect(almacen.escape() && almacen.pregunta == nil && almacen.encendidas.count == 1)
    }

    @Test("Sin poder guardar no se enciende y se dice por qué")
    func discoLleno() {
        archivo.falla = true
        let almacen = almacen()
        almacen.encender(.monitor)
        #expect(almacen.encendidas.isEmpty && almacen.fallo?.id == .monitor)
        #expect(falsa(almacen, .monitor).pasos.isEmpty)
    }

    @Test("Los ajustes van y vuelven del archivo, con las utilidades de una versión posterior")
    func archivoDeAjustes() throws {
        let archivo = AjustesUtilidadesArchivo(url: carpeta.url.appendingPathComponent("ajustes.json"))
        #expect(archivo.leer() == nil)
        try FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        try Data(#"{"orden":["del-futuro","monitor"],"ocultas":["monitor"]}"#.utf8).write(to: archivo.url)
        var ajustes = try #require(archivo.leer())
        #expect(ajustes.encendidas == [.monitor] && ajustes.oculta(.monitor) && !ajustes.enUtilidades)
        ajustes.encender(.portapapeles)
        ajustes.ponerAtajo(AtajoGlobal(tecla: 9, modificadores: [.control, .comando], etiqueta: "V"), a: ClaveAtajo(.portapapeles))
        try archivo.guardar(ajustes)
        #expect(archivo.leer() == ajustes)
        #expect(archivo.leer()?.orden == ["del-futuro", "monitor", "portapapeles"])
        try Data("roto".utf8).write(to: archivo.url)
        #expect(archivo.leer() == nil, "ilegible no es lo mismo que todo apagado")
    }

    @Test("Solo «Permitir» deja leer el portapapeles")
    func permisoDePegar() {
        #expect(PermisosUtilidadSistema.estado(.alwaysAllow) == .concedido)
        #expect(PermisosUtilidadSistema.estado(.default) == .sinPedir)
        #expect(PermisosUtilidadSistema.estado(.ask) == .falta)
        #expect(PermisosUtilidadSistema.estado(.alwaysDeny) == .falta)
    }

    @Test("Un porcentaje dentro de una frase se escribe bien en los tres idiomas")
    func porcentajes() {
        for clave in ["despierto.ayuda.bateria", "despierto.nota.bateria"] {
            for (codigo, cifra) in [("es", "20 %"), ("en", "20%"), ("zh-Hans", "20%")] {
                let texto = TextosMantenerActivo.t(clave, 20, locale: Locale(identifier: codigo))
                #expect(texto.contains(cifra) && texto.count { $0 == "%" } == 1, "\(texto)")
            }
        }
    }

    @Test("Un icono hecho imagen no sale boca abajo")
    func iconosDerechos() throws {
        let mapa = try #require(ImagenesIconoBarra.imagen(icono: .bajar, lado: 12).representations.first as? NSBitmapImageRep)
        // «Bajar» termina en punta abajo: en la mitad de abajo solo hay trazo cerca del centro.
        let filas = (0..<24).filter { y in (0..<24).contains { (mapa.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 } }
        let ultima = try #require(filas.last)
        #expect((0..<24).filter { (mapa.colorAt(x: $0, y: ultima)?.alphaComponent ?? 0) > 0.5 }.allSatisfy { (9...14).contains($0) })
    }

    @Test("Todas tienen nombre, icono y grupo propios en los tres idiomas")
    func catalogo() {
        #expect(Set(IdUtilidadBarra.allCases.map(\.icono)).count == IdUtilidadBarra.allCases.count)
        for codigo in ["es", "en", "zh-Hans"] {
            let nombres = IdUtilidadBarra.allCases.map { TextosUtilidades.t("utilidades.nombre.\($0.rawValue)", locale: Locale(identifier: codigo)) }
            #expect(Set(nombres).count == nombres.count && !nombres.contains { $0.hasPrefix("utilidades.") }, "\(codigo)")
        }
    }
}
