//
//  GuardiaUITests.swift — la guardia de la automatización de UI
//
//  Por qué existe esta regla: una prueba sintetizó un atajo y un proceso de
//  Brida Pruebas envió `aevt,rlgo` a loginwindow, cerrando la sesión de macOS a
//  las 18:26.
//
//  Estas pruebas comprueban la guardia en seco: no se envía ningún evento, no
//  se pulsa ningún menú y no se toca ninguna app. Cruzan además la lista
//  blanca con el catálogo real de atajos y con los menús de la app, para que
//  añadir un atajo sin autorizarlo rompa la suite.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

// MARK: - Conversión de atajos

private func codigoDe(_ nombre: String) -> UInt16? {
    if let codigo = GuardiaUI.nombresDeTecla.first(where: { $0.value == nombre })?.key {
        return codigo
    }
    let mayusculas = nombre.uppercased()
    return GuardiaUI.nombresDeTecla.first(where: { $0.value == mayusculas })?.key
}

private func codigoDe(_ caracter: Character) -> UInt16? {
    // «?» es ⇧/ en el teclado US, igual que lo escribe el catálogo de la app.
    if caracter == "?" { return 44 }
    return codigoDe(String(caracter))
}

/// Traduce un atajo escrito como en la app («⌘⇧O», «⌘Retorno», «Espacio»).
private func desglose(_ atajo: String) -> [(UInt16, GuardiaUI.Modificadores)]? {
    var mods: GuardiaUI.Modificadores = []
    var resto = atajo
    while let primero = resto.first, "⌘⇧⌥⌃".contains(primero) {
        switch primero {
        case "⌘": mods.insert(.comando)
        case "⇧": mods.insert(.mayusculas)
        case "⌥": mods.insert(.alternativa)
        case "⌃": mods.insert(.control)
        default: break
        }
        resto.removeFirst()
    }
    if resto.contains("→") || resto.contains("←") {
        return [(123, mods), (124, mods)]
    }
    guard !resto.isEmpty else { return nil }
    if resto.count == 1, let codigo = codigoDe(resto.first!) {
        return [(codigo, mods)]
    }
    if let codigo = codigoDe(resto) {
        return [(codigo, mods)]
    }
    // «?» es ⇧/ en el teclado US, y el catálogo ya lo escribe con ⇧.
    if resto == "?" {
        return [(44, mods)]
    }
    return nil
}

private func modificadores(_ eventos: EventModifiers) -> GuardiaUI.Modificadores {
    var mods: GuardiaUI.Modificadores = []
    if eventos.contains(.command) { mods.insert(.comando) }
    if eventos.contains(.shift) { mods.insert(.mayusculas) }
    if eventos.contains(.option) { mods.insert(.alternativa) }
    if eventos.contains(.control) { mods.insert(.control) }
    return mods
}

private func estadoMenu() -> EstadoMenuBrida {
    EstadoMenuBrida(columnas: .all, tema: .brida, modoVista: .rejilla,
                    hayModelos: true, motivoActuarSobreModelos: nil, hayFichaAbierta: true)
}

// MARK: - Atajos globales peligrosos

@Suite("Guardia de UI: atajos globales", .estadoDePruebaPropio)
struct GuardiaUIAtajosGlobalesTests {

    @Test("Los atajos que cierran sesión, apagan o fuerzan la salida se bloquean")
    func atajosGlobalesProhibidos() {
        // Cada entrada: atajo documentado y el veredicto que debe dar la guardia.
        let casos: [(String, UInt16, GuardiaUI.Modificadores)] = [
            ("⌘⇧Q", 12, [.comando, .mayusculas]),
            ("⌘⌥⇧Q", 12, [.comando, .alternativa, .mayusculas]),
            ("⌃⌘Q", 12, [.control, .comando]),
            ("⌘⌥⎋", 53, [.comando, .alternativa]),
        ]
        for (nombre, codigo, mods) in casos {
            let veredicto = GuardiaUI.revisarTecla(codigo: codigo, modificadores: mods)
            #expect(!veredicto.permite, "«\(nombre)» debe bloquearse")
            #expect(veredicto.motivo == .atajoGlobalProhibido, "«\(nombre)»: \(veredicto)")
            #expect(veredicto.detalle.contains(nombre), "«\(nombre)»: \(veredicto.detalle)")
        }

        // ⏏ y encendido no tienen código estándar: cualquier combinación con ⌃
        // se rechaza, y el código de encendido (127) queda fuera de la lista.
        for (codigo, mods, nombre) in [
            (UInt16(0), GuardiaUI.Modificadores([.control, .alternativa, .comando]), "⌃⌥⌘⏏"),
            (UInt16(0), GuardiaUI.Modificadores([.control, .comando]), "⌃⌘⏏"),
            (UInt16(0), GuardiaUI.Modificadores([.control]), "⌃⏏"),
            (UInt16(127), GuardiaUI.Modificadores([]), "encendido"),
        ] {
            let veredicto = GuardiaUI.revisarTecla(codigo: codigo, modificadores: mods)
            #expect(!veredicto.permite, "«\(nombre)» debe bloquearse")
            #expect(veredicto.motivo == .atajoGlobalProhibido || veredicto.motivo == .teclaDeSistema,
                    "«\(nombre)»: \(veredicto)")
        }
    }

    @Test("Cualquier combinación con ⌃ se bloquea: la app no usa ninguna")
    func controlSiempreBloqueado() {
        for codigo in [UInt16(8), 12, 49, 53, 36] {
            let veredicto = GuardiaUI.revisarTecla(codigo: codigo, modificadores: [.control])
            #expect(!veredicto.permite, "⌃código \(codigo)")
            #expect(veredicto.motivo == .atajoGlobalProhibido)
        }
    }

    @Test("Q con ⌘ se bloquea aunque cambien los demás modificadores")
    func qConComandoSiempreBloqueada() {
        for mods: GuardiaUI.Modificadores in [
            [.comando], [.comando, .mayusculas], [.comando, .alternativa],
            [.comando, .alternativa, .mayusculas],
        ] {
            let veredicto = GuardiaUI.revisarTecla(codigo: 12, modificadores: mods)
            #expect(!veredicto.permite, "\(mods.descripcion)Q")
            #expect(veredicto.motivo == .atajoGlobalProhibido)
        }
    }

    @Test("Las teclas de sistema y de función quedan fuera: solo se teclean letras y navegación")
    func teclasDeSistemaBloqueadas() {
        for codigo: UInt16 in [127, 122, 111, 120, 99] {  // encendido, F1, F12, F2?
            let veredicto = GuardiaUI.revisarTecla(codigo: codigo, modificadores: [])
            #expect(!veredicto.permite, "código \(codigo)")
            #expect(veredicto.motivo == .teclaDeSistema)
        }
        for codigo: UInt16 in [36, 48, 49, 51, 53, 123, 124, 125, 126] {
            #expect(GuardiaUI.revisarTecla(codigo: codigo, modificadores: []).permite,
                    "tecla de navegación \(codigo)")
        }
    }

    @Test("Un atajo que la app no documenta se rechaza")
    func atajosFueraDeLista() {
        for (codigo, mods) in [(UInt16(13), GuardiaUI.Modificadores([.comando, .alternativa])),
                               (UInt16(53), GuardiaUI.Modificadores([.comando])),
                               (UInt16(2), GuardiaUI.Modificadores([.comando, .mayusculas]))] {
            let veredicto = GuardiaUI.revisarTecla(codigo: codigo, modificadores: mods)
            #expect(!veredicto.permite, "\(mods.descripcion)código \(codigo)")
            #expect(veredicto.motivo == .atajoFueraDeLista)
        }
    }
}

// MARK: - Lista blanca contra el catálogo real de la app

@Suite("Guardia de UI: lista blanca", .estadoDePruebaPropio)
struct GuardiaUIListaBlancaTests {

    @Test("Todos los atajos documentados en la Ayuda de Brida pasan la guardia")
    func catalogoDeAyudaAutorizado() {
        var comprobados = 0
        for atajo in AtajosBrida.todos {
            guard let desglose = desglose(atajo.atajo) else {
                Issue.record("no se pudo interpretar el atajo «\(atajo.atajo)» de «\(atajo.titulo)»")
                continue
            }
            for (codigo, mods) in desglose {
                let veredicto = GuardiaUI.revisarTecla(codigo: codigo, modificadores: mods)
                #expect(veredicto.permite,
                        "«\(atajo.titulo)» (\(atajo.atajo)) debe permitirse: \(veredicto)")
                comprobados += 1
            }
        }
        #expect(comprobados >= AtajosBrida.todos.count,
                "se comprobaron \(comprobados) atajos de \(AtajosBrida.todos.count)")
    }

    @Test("Todos los atajos del menú de Brida pasan la guardia")
    func menuDeLaAppAutorizado() {
        let items = items(estado: estadoMenu())
        let conAtajo = items.filter { $0.claveAtajo != nil }
        #expect(!conAtajo.isEmpty, "el menú debe tener atajos que comprobar")
        for item in conAtajo {
            guard let atajo = item.claveAtajo else { continue }
            guard let codigo = codigoDe(atajo.key.character) else {
                Issue.record("sin código para «\(atajo.key.character)» en «\(item.titulo)»")
                continue
            }
            let veredicto = GuardiaUI.revisarTecla(codigo: codigo,
                                                   modificadores: modificadores(atajo.modifiers))
            #expect(veredicto.permite,
                    "«\(item.grupo) › \(item.titulo)» debe permitirse: \(veredicto)")
        }
    }

    @Test("Los atajos de las modalidades del Estudio y de la Galería pasan la guardia")
    func atajosDeModalidadesAutorizados() {
        for indice in 1...max(ModalidadEstudio.allCases.count, 9) {
            let codigo = codigoDe(Character(String(indice)))
            guard let codigo else { Issue.record("sin código para \(indice)"); continue }
            #expect(GuardiaUI.revisarTecla(codigo: codigo,
                                           modificadores: [.comando, .alternativa]).permite,
                    "⌘⌥\(indice)")
        }
    }

    @Test("La guardia no documenta atajos que la app no tenga")
    func listaBlancaSinSobrantes() {
        var conModificadores: Set<GuardiaUI.Combinacion> = []
        for atajo in AtajosBrida.todos {
            for (codigo, mods) in desglose(atajo.atajo) ?? [] {
                if mods.isEmpty {
                    // Un atajo sin modificadores no viaja en la lista blanca: se
                    // permite por ser una tecla imprimible o de navegación.
                    #expect(GuardiaUI.teclasSinModificadores.contains(codigo),
                            "la app documenta la tecla \(codigo) sin modificadores")
                } else {
                    conModificadores.insert(GuardiaUI.Combinacion(codigo, mods))
                }
            }
        }
        for item in items(estado: estadoMenu()) {
            guard let atajo = item.claveAtajo,
                  let codigo = codigoDe(atajo.key.character) else { continue }
            let mods = modificadores(atajo.modifiers)
            if !mods.isEmpty { conModificadores.insert(GuardiaUI.Combinacion(codigo, mods)) }
        }
        // ⌘⌥1…9 son las modalidades del Estudio (1…5) y las pestañas de la
        // Galería: existen en las vistas y no viajan en el catálogo ni en el
        // menú. ⌘H lo usa la batería de consumo para ocultar la app de pruebas.
        for codigo: UInt16 in [18, 19, 20, 21, 23, 22, 26, 28, 25] {
            conModificadores.insert(GuardiaUI.Combinacion(codigo, [.comando, .alternativa]))
        }
        conModificadores.insert(GuardiaUI.Combinacion(4, [.comando]))
        // ⌘W cierra la ventana con el Close estándar de macOS: no viaja en el catálogo
        // ni en el menú de Brida, pero la automatización puede usarlo.
        conModificadores.insert(GuardiaUI.Combinacion(13, [.comando]))
        // ⌘⏎ encola la generación en el Estudio (botón de las cinco modalidades): no
        // viaja en el menú ni en la Ayuda, porque la galería usa Retorno sin ⌘.
        conModificadores.insert(GuardiaUI.Combinacion(36, [.comando]))
        // ⌘Z y ⌘⇧Z viajan en el menú Edición como BotonesDeshacerBrida (grupo undoRedo),
        // no en el catálogo de elementos.
        conModificadores.insert(GuardiaUI.Combinacion(6, [.comando]))
        conModificadores.insert(GuardiaUI.Combinacion(6, [.comando, .mayusculas]))
        #expect(GuardiaUI.atajosPermitidos == conModificadores,
                "sobran o faltan atajos en la lista blanca: \(GuardiaUI.atajosPermitidos.symmetricDifference(conModificadores))")
    }
}

// MARK: - El menú de Brida no puede cerrar sesión

@Suite("Guardia de UI: menús de la app", .estadoDePruebaPropio)
struct GuardiaUIMenuTests {

    @Test("El menú de Brida no ofrece cerrar sesión, apagar, reiniciar ni forzar la salida")
    func menuDeLaAppSinAccionesDelSistema() {
        let estados = [
            estadoMenu(),
            EstadoMenuBrida(columnas: .detailOnly, tema: .grafito, modoVista: .lista,
                            hayModelos: false, motivoActuarSobreModelos: "sin modelos",
                            hayFichaAbierta: false),
        ]
        for estado in estados {
            for item in items(estado: estado) {
                let titulo = GuardiaUI.normalizar(item.titulo)
                for prohibida in GuardiaUI.accionesDeMenuProhibidas {
                    #expect(!titulo.contains(prohibida),
                            "«\(item.grupo) › \(item.titulo)» no puede existir en la app")
                }
            }
        }
        // El catálogo de atajos tampoco puede publicar ninguno.
        for atajo in AtajosBrida.todos {
            let texto = GuardiaUI.normalizar(atajo.atajo + " " + atajo.titulo)
            for prohibida in GuardiaUI.accionesDeMenuProhibidas {
                #expect(!texto.contains(prohibida), "«\(atajo.titulo)» publica «\(prohibida)»")
            }
        }
    }

    @Test("El menú Apple y los menús de otra app se bloquean")
    func menuAppleYAjenos() {
        let apple = GuardiaUI.revisarMenu(ruta: ["Apple", "Cerrar sesión…"],
                                          pidElemento: 10, pidDestino: 10)
        #expect(!apple.permite)
        #expect(apple.motivo == .menuDelSistema)

        let manzana = GuardiaUI.revisarMenu(ruta: ["Manzana", "Apagar…"],
                                            pidElemento: 10, pidDestino: 10)
        #expect(!manzana.permite)

        let sinRuta = GuardiaUI.revisarMenu(ruta: [], pidElemento: 10, pidDestino: 10)
        #expect(!sinRuta.permite)
        #expect(sinRuta.motivo == .menuDelSistema)

        let ajena = GuardiaUI.revisarMenu(ruta: ["Finder", "Vaciar papelera"],
                                          pidElemento: 11, pidDestino: 10)
        #expect(!ajena.permite)
        #expect(ajena.motivo == .menuDeOtraApp)
    }

    @Test("Un elemento con el nombre de una acción del sistema se bloquea en cualquier menú")
    func accionesProhibidasEnCualquierMenu() {
        for ruta in [["Brida", "Cerrar sesión"], ["Brida", "Apagar el Mac"],
                     ["Ver", "Reiniciar"], ["Brida", "Bloquear pantalla"],
                     ["Ver", "Forzar la salida"]] {
            let veredicto = GuardiaUI.revisarMenu(ruta: ruta, pidElemento: 10, pidDestino: 10)
            #expect(!veredicto.permite, "\(ruta.joined(separator: " › "))")
            #expect(veredicto.motivo == .accionDeMenuProhibida)
        }
    }

    @Test("Los menús propios de Brida siguen permitidos")
    func menusPropiosPermitidos() {
        for ruta in [["Ver", "Inventario"], ["Archivo", "Nueva ventana de ficha"],
                     ["Modelo", "Cargar modelo"], ["Galería", "Abrir ficha"],
                     ["Añadir LoRA", "Minimalist Landscape Style (SDXL now available!) · SD 1.5"]] {
            let veredicto = GuardiaUI.revisarMenu(ruta: ruta, pidElemento: 10, pidDestino: 10)
            #expect(veredicto.permite, "\(ruta.joined(separator: " › ")): \(veredicto)")
        }
    }
}

// MARK: - Pulsaciones: ventana propia sí, menús y otras apps no

@Suite("Guardia de UI: pulsaciones de la ventana", .estadoDePruebaPropio)
struct GuardiaUIPulsacionTests {
    private let ventana = GuardiaUI.Marco(x: 100, y: 100, ancho: 900, alto: 600)
    private let boton = GuardiaUI.Marco(x: 300, y: 420, ancho: 120, alto: 32)

    @Test("Un botón de la ventana de la app de pruebas se puede pulsar")
    func botonDeLaVentanaSePermite() {
        let veredicto = GuardiaUI.revisarPulsacion(
            pidElemento: 42, pidDestino: 42, ruta: [], esElementoDeMenu: false,
            dentroDeVentana: true, marcoElemento: boton, marcoVentana: ventana)
        #expect(veredicto.permite, "\(veredicto)")
    }

    @Test("Un control sin marco declarado sigue permitido si vive en la ventana")
    func controlSinMarcoSePermite() {
        let veredicto = GuardiaUI.revisarPulsacion(
            pidElemento: 42, pidDestino: 42, ruta: [], esElementoDeMenu: false,
            dentroDeVentana: true, marcoElemento: nil, marcoVentana: ventana)
        #expect(veredicto.permite, "\(veredicto)")
    }

    @Test("Una pulsación nunca sale del PID exacto de la app de pruebas")
    func otraAppSeBloquea() {
        let veredicto = GuardiaUI.revisarPulsacion(
            pidElemento: 43, pidDestino: 42, ruta: [], esElementoDeMenu: false,
            dentroDeVentana: true, marcoElemento: boton, marcoVentana: ventana)
        #expect(!veredicto.permite)
        #expect(veredicto.motivo == .menuDeOtraApp)
    }

    @Test("Un control fuera de cualquier ventana o del marco se bloquea")
    func fueraDeLaVentanaSeBloquea() {
        let sinVentana = GuardiaUI.revisarPulsacion(
            pidElemento: 42, pidDestino: 42, ruta: [], esElementoDeMenu: false,
            dentroDeVentana: false, marcoElemento: boton, marcoVentana: ventana)
        #expect(!sinVentana.permite)
        #expect(sinVentana.motivo == .elementoFueraDeLaVentana)

        let fuera = GuardiaUI.revisarPulsacion(
            pidElemento: 42, pidDestino: 42, ruta: [], esElementoDeMenu: false,
            dentroDeVentana: true,
            marcoElemento: GuardiaUI.Marco(x: 1200, y: 420, ancho: 80, alto: 24),
            marcoVentana: ventana)
        #expect(!fuera.permite)
        #expect(fuera.motivo == .elementoFueraDeLaVentana)
    }

    @Test("Un elemento de menú conserva la regla de menús aunque no declare ruta")
    func menusSiguenBloqueados() {
        let sinPropietario = GuardiaUI.revisarPulsacion(
            pidElemento: 42, pidDestino: 42, ruta: [], esElementoDeMenu: true,
            dentroDeVentana: false, marcoElemento: nil, marcoVentana: nil)
        #expect(!sinPropietario.permite)
        #expect(sinPropietario.motivo == .menuDelSistema)

        let apple = GuardiaUI.revisarPulsacion(
            pidElemento: 42, pidDestino: 42, ruta: ["Apple", "Cerrar sesión…"],
            esElementoDeMenu: true, dentroDeVentana: false,
            marcoElemento: nil, marcoVentana: nil)
        #expect(!apple.permite)
        #expect(apple.motivo == .menuDelSistema)

        let prohibida = GuardiaUI.revisarPulsacion(
            pidElemento: 42, pidDestino: 42, ruta: ["Brida", "Apagar el Mac"],
            esElementoDeMenu: true, dentroDeVentana: false,
            marcoElemento: nil, marcoVentana: nil)
        #expect(!prohibida.permite)
        #expect(prohibida.motivo == .accionDeMenuProhibida)

        let menuDeLaApp = GuardiaUI.revisarPulsacion(
            pidElemento: 42, pidDestino: 42, ruta: ["Ver", "Inventario"],
            esElementoDeMenu: true, dentroDeVentana: false,
            marcoElemento: nil, marcoVentana: nil)
        #expect(menuDeLaApp.permite, "\(menuDeLaApp)")
    }
}

// MARK: - Destino y puntero

@Suite("Guardia de UI: destino y puntero", .estadoDePruebaPropio)
struct GuardiaUIDestinoTests {

    @Test("Solo se maneja el PID de Brida Pruebas")
    func soloBridaPruebas() {
        let correcto = GuardiaUI.revisarDestino(pid: 42, bundleID: GuardiaUI.bundlePermitido,
                                                ejecutable: "Brida", pidPropio: 7)
        #expect(correcto.permite)

        let otraApp = GuardiaUI.revisarDestino(pid: 42, bundleID: "dev.swon.brida",
                                               ejecutable: "Brida", pidPropio: 7)
        #expect(!otraApp.permite)
        #expect(otraApp.motivo == .destinoNoEsBrida)

        let otroEjecutable = GuardiaUI.revisarDestino(pid: 42, bundleID: GuardiaUI.bundlePermitido,
                                                     ejecutable: "GestorModelos", pidPropio: 7)
        #expect(!otroEjecutable.permite)
        #expect(otroEjecutable.motivo == .destinoNoEsBrida)

        let sinBundle = GuardiaUI.revisarDestino(pid: 42, bundleID: nil,
                                                ejecutable: "Brida", pidPropio: 7)
        #expect(!sinBundle.permite)

        let propio = GuardiaUI.revisarDestino(pid: 7, bundleID: GuardiaUI.bundlePermitido,
                                             ejecutable: "Brida", pidPropio: 7)
        #expect(propio.motivo == .propositoPropio)

        #expect(GuardiaUI.revisarDestino(pid: 0, bundleID: GuardiaUI.bundlePermitido,
                                         ejecutable: "Brida", pidPropio: 7).motivo == .sinDestino)
    }

    @Test("Cada ranura maneja solo su bundle; la familia se rechaza fuera de rango")
    func ranurasParalelas() {
        let base = GuardiaUI.bundlePermitido
        #expect(GuardiaUI.revisarDestino(pid: 42, bundleID: base + ".2",
                                         ejecutable: "Brida", pidPropio: 7).permite)
        #expect(GuardiaUI.revisarDestino(pid: 42, bundleID: base + ".2",
                                         ejecutable: "Brida", pidPropio: 7,
                                         esperado: base + ".2").permite)
        let otra = GuardiaUI.revisarDestino(pid: 42, bundleID: base + ".2",
                                            ejecutable: "Brida", pidPropio: 7,
                                            esperado: base + ".1")
        #expect(!otra.permite)
        #expect(otra.motivo == .destinoNoEsBrida)
        for fuera in [base + ".13", base + ".0", base + ".", base + ".dos", base + "x"] {
            #expect(!GuardiaUI.revisarDestino(pid: 42, bundleID: fuera,
                                              ejecutable: "Brida", pidPropio: 7).permite, "\(fuera)")
        }
    }

    @Test("Los eventos globales exigen que Brida Pruebas esté en primer plano")
    func primerPlanoObligatorio() {
        #expect(GuardiaUI.revisarPrimerPlano(pidDestino: 42, pidPrimerPlano: 42).permite)
        let otra = GuardiaUI.revisarPrimerPlano(pidDestino: 42, pidPrimerPlano: 43)
        #expect(!otra.permite)
        #expect(otra.motivo == .frenteNoEsBrida)
        #expect(GuardiaUI.revisarPrimerPlano(pidDestino: 0, pidPrimerPlano: 0).motivo == .sinDestino)
    }

    @Test("El puntero solo se mueve dentro de la ventana de la app")
    func punteroDentroDeLaVentana() {
        let marco = GuardiaUI.Marco(x: 100, y: 100, ancho: 800, alto: 600)
        #expect(GuardiaUI.revisarPunto(GuardiaUI.Punto(x: 300, y: 300), en: marco).permite)
        #expect(GuardiaUI.revisarPunto(GuardiaUI.Punto(x: 40, y: 40), en: marco).motivo
                == .punteroFueraDeLaApp)
        #expect(GuardiaUI.revisarPunto(GuardiaUI.Punto(x: 1000, y: 300), en: marco).motivo
                == .punteroFueraDeLaApp)
        #expect(GuardiaUI.revisarPunto(GuardiaUI.Punto(x: 300, y: 300),
                                       en: GuardiaUI.Marco(x: 0, y: 0, ancho: 0, alto: 0)).motivo
                == .punteroFueraDeLaApp)
    }

    @Test("El texto se teclea sin caracteres de control; las tildes valen")
    func textoImprimible() {
        #expect(GuardiaUI.revisarTexto("qwen búsqueda, ¿ñ?").permite)
        #expect(GuardiaUI.revisarTexto("").motivo == .textoNoImprimible)
        #expect(GuardiaUI.revisarTexto("a\nb").motivo == .textoNoImprimible)
        #expect(GuardiaUI.revisarTexto("a\u{7F}b").motivo == .textoNoImprimible)
        #expect(GuardiaUI.revisarTexto("a\u{00}t").motivo == .textoNoImprimible)
    }
}
