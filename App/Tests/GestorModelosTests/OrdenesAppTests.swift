// portabilidad: fixture sintético — carpeta personal temporal y preferencias en memoria
//
//  OrdenesAppTests.swift — las órdenes sin ventana con las que el Asistente usa la app
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@MainActor
@Suite("Órdenes de la app para el Asistente", .estadoDePruebaPropio)
struct OrdenesAppTests {
    /// Claves de Ajustes que el Asistente no ofrece, con su motivo.
    private static let sinOrden: [String: String] = [
        "programaPrincipalPedido": "Lo que falta por instalar de OMP y su terminal; se pide con herramienta_instalar.",
        "iconoConEstilo": "va dentro de `icono_dock`: su valor «estilo» lo activa y cualquier otro lo quita",
        "iconoColeccion": "se elige en Ajustes, dentro de la colección de iconos; la orden de icono del Dock lo deja en «Como el estilo»",
        "aspecto.acento": "va dentro de `estilo`: «coral» elige «Brida» con ese acento",
        "aspecto.guardados": "los estilos con nombre de la persona: el Asistente cambia el vigente, no su colección",
        "aspecto.cristalSiempre": "se aparta de un ajuste de accesibilidad de macOS, y eso lo decide la persona",
        "avisos.permisoConcedido": "permiso de macOS",
        "copia.programada.ajustes": "elige la carpeta y qué se copia",
    ]
    /// Recuerdan cómo dejó la persona cada vista; no son ajustes.
    private static let estadoDeVista: Set<String> = [
        "brida.motores.vistos.v1", "brida.motores.vistos.inicializado.v1", "columnasVisibles", "civitai.modoVista",
        "comparador.modelos.v1", "gestorModelos.visor3D.fondo", "galeria.artefactos.barraPlegada",
        "galeria.filtros.plegados", "inventario.barraFiltrosPlegada", "inventario.facetas",
        "recomendados.barraFiltrosPlegada", "busqueda.semantica.barraPlegada", "ajustes.copia.barraFiltrosPlegada",
        "seccionSeleccionada", "brida.restauracion.v1", "primeraEjecucion.comprobacionesMostradas",
        "revision.modo", "revision.todos-seguidos",
    ]

    private final class Casa {
        let hogar = FileManager.default.temporaryDirectory.appending(path: "ordenes-app-\(UUID().uuidString)")
        let defaults = PreferenciasEnMemoria()
        private(set) var avisos = 0

        func pedir(_ orden: String..., entrada: [String: String] = [:]) throws -> (json: [String: Any], codigo: Int32) {
            let datos = try JSONSerialization.data(withJSONObject: entrada)
            var contexto = ContextoOrdenApp(hogar: hogar, defaults: defaults,
                                            conector: ContextoOrdenApp.conector(hogar: hogar, entorno: ["HOME": hogar.path]),
                                            carpetas: .de(hogar, entorno: [:]))
            contexto.avisar = { self.avisos += 1 }
            let salida = OrdenesApp.responder(orden, en: contexto) { datos }
            return (try #require(JSONSerialization.jsonObject(with: salida.datos) as? [String: Any]), salida.codigo)
        }

        deinit { try? FileManager.default.removeItem(at: hogar) }
    }

    @Test("Cada preferencia se ve, se cambia a todos sus valores y la app la lee igual")
    func cambiarPreferencias() throws {
        let casa = Casa()
        for preferencia in PreferenciaOrden.todas {
            for valor in preferencia.valores {
                let cambio = try casa.pedir("preferencias", "cambiar", "--json-stdin",
                                            entrada: ["preferencia": preferencia.id, "valor": valor])
                #expect(cambio.codigo == 0 && cambio.json["ahora"] as? String == valor, "\(preferencia.id): \(cambio.json)")
                #expect(preferencia.leer(PreferenciasGuardadas(casa.defaults)) == valor)
            }
        }
        #expect(casa.avisos == PreferenciaOrden.todas.reduce(0) { $0 + $1.valores.count })
        #expect(Set(PreferenciaOrden.todas.map(\.id)).count == PreferenciaOrden.todas.count)
    }

    @Test("Con otra carpeta personal, los cambios se guardan en ella y el segundo también se confirma")
    func otraCarpetaPersonal() throws {
        let casa = Casa()
        let carpeta = casa.hogar.appending(path: "Library/Preferences")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        for (antes, valor) in [("animado", "estatico"), ("estatico", "ninguno"), ("ninguno", "animado")] {
            let datos = try JSONSerialization.data(withJSONObject: ["preferencia": "fondo", "valor": valor])
            let salida = OrdenesApp.responder(["preferencias", "cambiar", "--json-stdin"],
                                              en: .deOtraCarpeta(casa.hogar, entorno: [:])) { datos }
            let json = try #require(JSONSerialization.jsonObject(with: salida.datos) as? [String: Any])
            #expect(json["antes"] as? String == antes && json["ahora"] as? String == valor, "\(json)")
        }
        let guardadas = try #require(ContextoOrdenApp.deOtraCarpeta(casa.hogar, entorno: [:]).guardadas)
        #expect(guardadas().string(forKey: "fondoModo") == "animado")
        let deLaCuenta = URL.libraryDirectory.appending(path: "Preferences/brida-app.plist")
        #expect(!FileManager.default.fileExists(atPath: deLaCuenta.path))
    }

    @Test("Un valor que no existe o una preferencia desconocida se rechazan sin guardar nada")
    func preferenciaRechazada() throws {
        let casa = Casa()
        for pedido in [["preferencia": "fondo", "valor": "arcoíris"], ["preferencia": "inventada", "valor": "si"]] {
            #expect(try casa.pedir("preferencias", "cambiar", "--json-stdin", entrada: pedido).codigo == 1)
        }
        #expect(try casa.pedir("preferencias", "cambiar", "--json-stdin", entrada: ["valor": "si"]).codigo == 2)
        #expect(try casa.pedir("preferencias", "borrar").codigo == 1)
        #expect(casa.avisos == 0)
    }

    @Test("Privacidad, permisos y credenciales no se cambian desde el Asistente: dice dónde hacerlo")
    func preferenciasDeLaPersona() throws {
        let casa = Casa()
        let filas = try #require(try casa.pedir("preferencias", "ver", "--json").json["preferencias"] as? [[String: Any]])
        for ajuste in PreferenciaDeLaPersona.todas {
            #expect(filas.first { $0["id"] as? String == ajuste.id }?["donde_se_cambia"] as? String == ajuste.donde)
            let intento = try casa.pedir("preferencias", "cambiar", "--json-stdin",
                                         entrada: ["preferencia": ajuste.id, "valor": "si"])
            #expect(intento.codigo == 1)
            #expect((intento.json["error"] as? [String: Any])?["mensaje"] as? String == ajuste.donde)
        }
        #expect(casa.defaults.object(forKey: "indexarChatsSpotlight") == nil && casa.avisos == 0)
    }

    @Test("El modo seguro solo se activa con su propia orden, que dice cómo quitarlo; ninguna lo quita")
    func modoSeguro() throws {
        let casa = Casa()
        for valor in ["si", "no"] {
            #expect(try casa.pedir("preferencias", "cambiar", "--json-stdin",
                                   entrada: ["preferencia": "modo_seguro", "valor": valor]).codigo == 1)
        }
        #expect(casa.defaults.object(forKey: ModoSeguro.clavePreferencia) == nil && casa.avisos == 0)
        let activado = try casa.pedir("preferencias", "activar-modo-seguro", "--json")
        #expect(activado.codigo == 0 && activado.json["ahora"] as? String == "si")
        #expect(activado.json["efecto"] as? String == PreferenciaDeLaPersona.modoSeguro.donde)
        #expect(PreferenciasGuardadas(casa.defaults).app.modoSeguro && casa.avisos == 1)
        #expect(try casa.pedir("preferencias", "cambiar", "--json-stdin",
                               entrada: ["preferencia": "modo_seguro", "valor": "no"]).codigo == 1)
        #expect(PreferenciasGuardadas(casa.defaults).app.modoSeguro)
    }

    @Test("Ninguna preferencia que se restablece en Ajustes queda fuera sin motivo")
    func preferenciasCompletas() {
        let ofrecidas = Set(PreferenciaOrden.todas.map(\.clave))
        let dePersona: Set<String> = [ModoSeguro.clavePreferencia, "avisosLocales", "indexarChatsSpotlight", "atajosPersonalizados"]
        let ajustes = InventarioClavesBrida.claves.filter { $0.clasificacion == .restablecer && $0.tipo == .literal }
        let fuera = ajustes.map(\.clave).filter {
            !ofrecidas.contains($0) && !dePersona.contains($0) && Self.sinOrden[$0] == nil && !Self.estadoDeVista.contains($0)
        }
        #expect(fuera.isEmpty, "Dale una orden o un motivo: \(fuera)")
    }

    @Test("La app abierta vuelve a leer lo que cambió la orden")
    func releer() throws {
        let casa = Casa()
        let abierta = PreferenciasGuardadas(casa.defaults)
        _ = try casa.pedir("preferencias", "cambiar", "--json-stdin", entrada: ["preferencia": "tamano_texto", "valor": "grande"])
        _ = try casa.pedir("preferencias", "cambiar", "--json-stdin", entrada: ["preferencia": "contenido_adultos", "valor": "si"])
        abierta.app.releer()
        abierta.civitai.releer()
        #expect(abierta.app.tamanoTexto.rawValue == "grande" && abierta.civitai.contenidoAdultos)
    }

    @Test("Un harness que no se puede conectar devuelve el motivo y no escribe nada")
    func harnessRechazado() throws {
        let casa = Casa()
        let filas = try #require(try casa.pedir("harness", "ver", "--json").json["harnesses"] as? [[String: Any]])
        #expect(filas.contains { $0["id"] as? String == "opencode" && $0["conectado"] as? Bool == false })
        let conectar = try casa.pedir("harness", "preparar", "--json-stdin", entrada: ["accion": "conectar", "harness": "opencode"])
        #expect(conectar.codigo == 1 && conectar.json["error"] != nil)
        #expect(!FileManager.default.fileExists(atPath: casa.hogar.path))
        #expect(try casa.pedir("harness", "aplicar", "--json-stdin", entrada: ["accion": "conectar", "harness": "opencode"]).codigo == 1)
    }
}
