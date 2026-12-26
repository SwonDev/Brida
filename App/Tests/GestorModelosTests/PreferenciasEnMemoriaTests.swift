//
//  PreferenciasEnMemoriaTests.swift
//
//  `PreferenciasEnMemoria` debe comportarse como un `UserDefaults` real en lo que
//  usan la app y las pruebas: conversión de tipos al leer, `register(defaults:)`,
//  observación por clave (KVO) y `didChangeNotification`. Cada prueba compara
//  contra un dominio real temporal de ruta absoluta (`DominioRealTemporal`), que
//  no pasa por ~/Library/Preferences y se elimina al terminar.
//

import Foundation
import SwiftUI
import Testing
@testable import GestorModelos

extension UserDefaults {
    /// Clave observable por KVO: igual que las extensiones `@objc dynamic` que se
    /// usan con `UserDefaults.observe(_:)`.
    @objc dynamic var claveObservada: String? { string(forKey: "claveObservada") }
}

/// Recoge de forma segura lo que llega desde observadores.
private final class RecogidaDeAvisos<Valor: Sendable>: @unchecked Sendable {
    private let cerrojo = NSLock()
    private var valores: [Valor] = []
    func anadir(_ valor: Valor) { cerrojo.lock(); valores.append(valor); cerrojo.unlock() }
    var todos: [Valor] { cerrojo.lock(); defer { cerrojo.unlock() }; return valores }
}

@Suite("PreferenciasEnMemoria frente a UserDefaults real", .serialized, .estadoDePruebaPropio)
struct PreferenciasEnMemoriaTests {

    // MARK: Utilidades

    /// Resumen de todo lo que un lector puede preguntar por una clave.
    private func huella(_ defaults: UserDefaults, _ clave: String) -> String {
        let objeto = defaults.object(forKey: clave)
        let tipo: String = switch objeto {
        case nil: "nil"
        case is String: "String"
        case is Data: "Data"
        case is Date: "Date"
        case let numero as NSNumber:
            CFGetTypeID(numero) == CFBooleanGetTypeID() ? "Bool" : "Number"
        case is [Any]: "Array"
        case is [String: Any]: "Dict"
        default: "\(Swift.type(of: objeto!))"
        }
        return [
            "obj=\(tipo)",
            "str=\(defaults.string(forKey: clave) ?? "nil")",
            "bool=\(defaults.bool(forKey: clave))",
            "int=\(defaults.integer(forKey: clave))",
            "flt=\(defaults.float(forKey: clave))",
            "dbl=\(defaults.double(forKey: clave))",
            "data=\(defaults.data(forKey: clave).map { String($0.count) } ?? "nil")",
            "sarr=\(defaults.stringArray(forKey: clave).map { "\($0)" } ?? "nil")",
            "arr=\(defaults.array(forKey: clave).map { String($0.count) } ?? "nil")",
            "dic=\(defaults.dictionary(forKey: clave).map { String($0.count) } ?? "nil")",
            "url=\(defaults.url(forKey: clave).map(\.absoluteString) ?? "nil")",
        ].joined(separator: " ")
    }

    private func esperar(hasta limite: Duration = .seconds(120), _ condicion: () -> Bool) async {
        let reloj = ContinuousClock()
        let fin = reloj.now.advanced(by: limite)
        while !condicion(), reloj.now < fin { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: Lectura y escritura tipadas

    @Test("Cada valor se lee igual que en un UserDefaults real, en todos los accesores")
    func lecturasIgualesQueElReal() throws {
        let real = try DominioRealTemporal()
        let memoria = DefaultsDePrueba.nuevo()

        let cadenas = ["hola", "7", "-3", "3.9", " 7", "7 ", "7abc", "abc", "", "1", "0", "Y", "YES", "yes",
                       "true", "TRUE", "t", "false", "no", "1e2", "0x10", "+4", "00", "2147483648",
                       "9223372036854775807", "9223372036854775808", "1.5e3", "NaN", "inf"]
        var casos: [(String, Any)] = cadenas.enumerated().map { ("cadena\($0.offset)", $0.element) }
        casos += [
            ("int", 3), ("negativo", -2), ("decimal", 2.5), ("verdadero", true), ("falso", false),
            ("cero", NSNumber(value: 0)), ("mediaUnidad", NSNumber(value: 0.5)),
            ("casiCuatro", NSNumber(value: 3.9)), ("maximo", NSNumber(value: Int64.max)),
            ("enorme", NSNumber(value: 1e20)),
            ("datos", Data([1, 2, 3])), ("fecha", Date(timeIntervalSince1970: 1_000)),
            ("listaTextos", ["a", "b"]), ("listaMixta", ["a", 1] as [Any]), ("listaNumeros", [1, 2]),
            ("listaVacia", [Any]()), ("diccionario", ["k": 1]), ("diccionarioTextos", ["k": "v"]),
        ]
        for (clave, valor) in casos {
            real.defaults.set(valor, forKey: clave)
            memoria.set(valor, forKey: clave)
            #expect(huella(memoria, clave) == huella(real.defaults, clave), "clave \(clave)")
        }
        // Clave que no existe.
        #expect(huella(memoria, "noExiste") == huella(real.defaults, "noExiste"))
    }

    @Test("Los setters tipados guardan lo mismo que el real")
    func settersTipadosIgualesQueElReal() throws {
        let real = try DominioRealTemporal()
        let memoria = DefaultsDePrueba.nuevo()
        let archivo = URL(fileURLWithPath: "/prueba/x/y")
        let web = try #require(URL(string: "https://a.b/c?d=1"))

        for defaults in [real.defaults, memoria] {
            defaults.set(5, forKey: "entero")
            defaults.set(Float(1.5), forKey: "float")
            defaults.set(2.25, forKey: "double")
            defaults.set(true, forKey: "bool")
            defaults.set(archivo, forKey: "urlArchivo")
            defaults.set(web, forKey: "urlWeb")
        }
        for clave in ["entero", "float", "double", "bool", "urlArchivo", "urlWeb"] {
            #expect(huella(memoria, clave) == huella(real.defaults, clave), "clave \(clave)")
        }
        #expect(memoria.url(forKey: "urlArchivo") == archivo)
        #expect(memoria.url(forKey: "urlWeb") == web)

        for defaults in [real.defaults, memoria] {
            defaults.set(nil as URL?, forKey: "urlWeb")
            defaults.set(nil as Any?, forKey: "bool")
        }
        #expect(huella(memoria, "urlWeb") == huella(real.defaults, "urlWeb"))
        #expect(huella(memoria, "bool") == huella(real.defaults, "bool"))
        #expect(memoria.object(forKey: "bool") == nil)
    }

    // MARK: Registro de valores por defecto

    @Test("register(defaults) da valores de menor prioridad que lo guardado")
    func registroComoElReal() throws {
        let real = try DominioRealTemporal()
        let memoria = DefaultsDePrueba.nuevo()

        for defaults in [real.defaults, memoria] {
            defaults.set("guardado", forKey: "ambos")
            defaults.register(defaults: ["ambos": "registrado", "soloRegistro": "r", "numero": 4, "activo": true])
        }
        for clave in ["ambos", "soloRegistro", "numero", "activo", "noExiste"] {
            #expect(huella(memoria, clave) == huella(real.defaults, clave), "tras registrar: \(clave)")
        }
        #expect(memoria.string(forKey: "ambos") == "guardado")
        #expect(memoria.string(forKey: "soloRegistro") == "r")
        #expect(memoria.integer(forKey: "numero") == 4)
        #expect(memoria.bool(forKey: "activo"))

        // Borrar lo guardado deja ver de nuevo el valor registrado.
        for defaults in [real.defaults, memoria] {
            defaults.removeObject(forKey: "ambos")
            defaults.set("nuevo", forKey: "soloRegistro")
        }
        for clave in ["ambos", "soloRegistro"] {
            #expect(huella(memoria, clave) == huella(real.defaults, clave), "tras borrar: \(clave)")
        }
        #expect(memoria.string(forKey: "ambos") == "registrado")

        // dictionaryRepresentation incluye registro y guardado, con el guardado ganando.
        let representacion = memoria.dictionaryRepresentation()
        #expect(representacion["ambos"] as? String == "registrado")
        #expect(representacion["soloRegistro"] as? String == "nuevo")
        #expect(representacion["numero"] as? Int == 4)
        let representacionReal = real.defaults.dictionaryRepresentation()
        #expect(representacionReal["ambos"] as? String == "registrado")
        #expect(representacionReal["soloRegistro"] as? String == "nuevo")

        // Vaciar el dominio persistente deja solo el registro.
        real.defaults.removePersistentDomain(forName: real.ruta)
        memoria.removePersistentDomain(forName: "da-igual")
        for clave in ["ambos", "soloRegistro", "numero"] {
            #expect(huella(memoria, clave) == huella(real.defaults, clave), "tras vaciar: \(clave)")
        }
    }

    @Test("El registro y los valores de una instancia no se ven desde otra")
    func instanciasIndependientes() {
        let uno = DefaultsDePrueba.nuevo()
        let otro = DefaultsDePrueba.nuevo()
        uno.register(defaults: ["registrado": "x"])
        uno.set("valor", forKey: "clave")
        #expect(otro.string(forKey: "registrado") == nil)
        #expect(otro.string(forKey: "clave") == nil)
    }

    // MARK: Observación

    @Test("KVO por clave avisa igual que el real: antiguo y nuevo valor en cada cambio")
    func observacionKVOComoElReal() async throws {
        let real = try DominioRealTemporal()
        let memoria = DefaultsDePrueba.nuevo()

        func cambios(_ defaults: UserDefaults) async -> [String] {
            let registro = RecogidaDeAvisos<String>()
            let observacion = defaults.observe(\.claveObservada, options: [.old, .new]) { _, cambio in
                registro.anadir("\(cambio.oldValue.flatMap { $0 } ?? "nil")→\(cambio.newValue.flatMap { $0 } ?? "nil")")
            }
            defaults.set("uno", forKey: "claveObservada")
            defaults.set("dos", forKey: "claveObservada")
            defaults.removeObject(forKey: "claveObservada")
            defaults.set("tres", forKey: "otraClave")   // no debe avisar de claveObservada
            await esperar { registro.todos.count >= 3 }
            observacion.invalidate()
            return registro.todos
        }

        let esperado = await cambios(real.defaults)
        let obtenido = await cambios(memoria)
        #expect(esperado == ["nil→uno", "uno→dos", "dos→nil"], "referencia real: \(esperado)")
        #expect(obtenido == esperado, "memoria: \(obtenido) — real: \(esperado)")
    }

    @Test("didChangeNotification se publica en cada cambio, como en el real")
    func notificacionDeCambio() async throws {
        let real = try DominioRealTemporal()
        let memoria = DefaultsDePrueba.nuevo()

        func avisos(_ defaults: UserDefaults) async -> Int {
            let registro = RecogidaDeAvisos<Int>()
            let observador = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: nil
            ) { notificacion in
                // El real publica con el propio UserDefaults como objeto.
                if (notificacion.object as? UserDefaults) === defaults { registro.anadir(1) }
            }
            defer { NotificationCenter.default.removeObserver(observador) }
            defaults.set("a", forKey: "k")
            defaults.removeObject(forKey: "k")
            await esperar { !registro.todos.isEmpty }
            return registro.todos.count
        }

        let reales = await avisos(real.defaults)
        let enMemoria = await avisos(memoria)
        #expect(reales >= 1, "el real no avisó: la prueba no mide nada")
        #expect(enMemoria >= 1, "la memoria no avisó de ningún cambio")
    }

    // MARK: Aislamiento

    @MainActor
    @Test("Menú, paleta y galería leen y escriben en el mismo almacén inyectado")
    func accionesVistaCivitaiUsanElAlmacenInyectado() {
        let memoria = DefaultsDePrueba.nuevo()
        let estado = EstadoSecciones(defaults: memoria)
        let preferencias = PreferenciasApp(defaults: memoria, deshacer: PilaDeshacer())
        let panel = PanelGlobal()
        let valorEstandarAntes = UserDefaults.standard.object(forKey: ModoVistaCivitai.clave) as? String

        #expect(ejecutarComandoUI("ver.lista", estado: estado,
                                  preferencias: preferencias, panel: panel))
        #expect(memoria.string(forKey: ModoVistaCivitai.clave) == ModoVistaCivitai.lista.rawValue)
        #expect(ModoVistaCivitai.inicial(defaults: memoria) == .lista)

        ejecutarAccionPaleta(.vista(.rejilla), estado: estado,
                             preferencias: preferencias, buscarSemantico: { _ in })
        #expect(memoria.string(forKey: ModoVistaCivitai.clave) == ModoVistaCivitai.rejilla.rawValue)
        #expect(ModoVistaCivitai.inicial(defaults: memoria) == .rejilla)

        // Ejecuta el mismo Binding que BarraFiltrosBrida usa en la galería.
        let almacenamientoGaleria = Binding<String>(
            get: { memoria.string(forKey: ModoVistaCivitai.clave) ?? ModoVistaCivitai.valorInicial.rawValue },
            set: { memoria.set($0, forKey: ModoVistaCivitai.clave) }
        )
        enlaceModoVistaCivitai(almacenamientoGaleria, estado: estado).wrappedValue = .lista
        #expect(memoria.string(forKey: ModoVistaCivitai.clave) == ModoVistaCivitai.lista.rawValue)
        #expect(ModoVistaCivitai.inicial(defaults: memoria) == .lista)
        #expect((UserDefaults.standard.object(forKey: ModoVistaCivitai.clave) as? String) == valorEstandarAntes)
    }

    @Test("Ningún método de escritura llega al dominio estándar del proceso")
    func ningunaEscrituraLlegaAlDominioEstandar() throws {
        let memoria = DefaultsDePrueba.nuevo()
        let etiqueta = UUID().uuidString
        func clave(_ nombre: String) -> String { "preferencias-de-prueba.\(nombre).\(etiqueta)" }

        memoria.set("texto", forKey: clave("objeto"))
        memoria.setValue("kvc", forKey: clave("kvc"))
        memoria.set(1, forKey: clave("entero"))
        memoria.set(Float(1), forKey: clave("float"))
        memoria.set(1.5, forKey: clave("double"))
        memoria.set(true, forKey: clave("bool"))
        memoria.set(URL(fileURLWithPath: "/tmp/x"), forKey: clave("urlArchivo"))
        memoria.set(try #require(URL(string: "https://a.b")), forKey: clave("urlWeb"))
        memoria.register(defaults: [clave("registro"): "r"])
        memoria.setPersistentDomain([clave("dominio"): 1], forName: "da-igual")
        memoria.removeObject(forKey: clave("objeto"))
        _ = memoria.synchronize()

        let estandar = UserDefaults.standard.dictionaryRepresentation()
        let filtradas = estandar.keys.filter { $0.contains(etiqueta) }
        #expect(filtradas.isEmpty, "Se filtraron al dominio estándar: \(filtradas.sorted())")
        #expect(UserDefaults.standard.object(forKey: clave("entero")) == nil)
        #expect(UserDefaults.standard.object(forKey: clave("registro")) == nil)
    }

    @Test("Usar el helper no crea ningún dominio de preferencias")
    func helperNoTocaPlists() {
        // Se pregunta a cfprefsd por los dominios con la etiqueta única en lugar de listar
        // ~/Library/Preferences: las pruebas no leen el ~/Library real (esa API ignora HOME).
        // El dominio compartido del proceso (`xctest`) lo vigila `scripts/guardia-preferencias.sh`.
        let etiqueta = "preferencias-de-prueba.\(UUID().uuidString)"
        for indice in 0..<200 {
            let defaults = DefaultsDePrueba.nuevo()
            defaults.set("valor-\(indice)", forKey: etiqueta)
            defaults.set(indice, forKey: "entero")
            defaults.register(defaults: ["registrado": indice])
            defaults.setPersistentDomain([etiqueta: indice], forName: etiqueta)
            defaults.removeObject(forKey: etiqueta)
        }
        let claves = CFPreferencesCopyKeyList(
            etiqueta as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String]
        #expect(claves?.isEmpty ?? true, "Apareció un dominio con la etiqueta de la prueba: \(claves ?? [])")
        #expect(UserDefaults.standard.persistentDomain(forName: etiqueta) == nil)
        #expect(UserDefaults.standard.object(forKey: etiqueta) == nil)
    }
}
