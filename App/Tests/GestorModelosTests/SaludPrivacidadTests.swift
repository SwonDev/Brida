//
//  SaludPrivacidadTests — térmica, presión y centro de privacidad
//

import Dispatch
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Salud y privacidad", .estadoDePruebaPropio)
@MainActor
struct SaludPrivacidadTests {

    @Test("Una térmica seria avisa y sugiere pausar, pero no acciona la guardia")
    func termicaSeriosa() {
        let seria = EstadoTermico(texto: "seria")
        #expect(seria == .serio)
        #expect(seria == EstadoTermico(.serious))
        #expect(seria.etiqueta == "Serio")
        #expect(seria.aviso?.contains("Pausa la medición") == true)
        #expect(seria.sugierePausarBenchmark)
        #expect(seria.anotacionResultado == "térmica seria")

        let banda = EstadoCondiciones(activas: [.temperatura])
        #expect(banda.banda == .temperatura)
        for accion in AccionAfectable.allCases {
            #expect(banda.motivoBloqueo(para: accion) == nil, "la térmica no bloquea \(accion)")
        }

        let normal = EstadoTermico(texto: "nominal")
        #expect(!normal.sugierePausarBenchmark)
        #expect(normal.aviso == nil)
        #expect(normal.anotacionResultado == nil)
        #expect(EstadoTermico(.critical).anotacionResultado == "térmica crítica")
        #expect(PresionMemoria(DispatchSource.MemoryPressureEvent.critical).aviso?.contains("Pausa") == true)
        #expect(PresionMemoria(DispatchSource.MemoryPressureEvent()).aviso == nil)
        // El nivel del núcleo: 1, 2 y 4. Cualquier otro no se sabe, y no es «normal».
        #expect([1, 2, 4, 3, 0].map { PresionMemoria(nivel: $0) } == [.normal, .advertencia, .critica, nil, nil])
    }

    @Test("La presión crítica también avisa sin deshabilitar acciones")
    func presionCritica() {
        let banda = EstadoCondiciones(activas: [.presionMemoria])
        #expect(banda.banda == .presionMemoria)
        #expect(banda.motivoBloqueo(para: .descargar) == nil)
        #expect(banda.motivoBloqueo(para: .instalarMotor) == nil)
    }


    @Test("El registro guarda solo host, bytes y hora: nunca consultas ni cabeceras")
    func registroSinConsultas() {
        let registro = RegistroPrivacidad()
        registro.registrar(host: "image.civitai.com?token=secreto&width=450", bytes: 2048)
        registro.registrar(host: "evil.example.com", bytes: 99)
        let entradas = registro.entradas()
        #expect(entradas.count == 1)
        #expect(entradas[0].host == "image.civitai.com")
        #expect(entradas[0].bytes == 2048)
        let volcado = String(describing: entradas)
        for prohibido in ["token", "secreto", "width", "?", "&", "Authorization"] {
            #expect(!volcado.contains(prohibido), "el registro filtró \(prohibido)")
        }
        for i in 0..<120 { registro.registrar(host: "blobs-b2.civitai.com", bytes: i) }
        #expect(registro.entradas().count == RegistroPrivacidad.maxEntradas)
        registro.limpiar()
        #expect(registro.entradas().isEmpty)
    }

    @Test("Ajustes no monta el centro de privacidad dentro de su rejilla")
    func ajustesNoSeBloquea() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        let ajustes = try String(contentsOf: raiz.appendingPathComponent("VistaAjustes.swift"), encoding: .utf8)
        let centro = try String(contentsOf: raiz.appendingPathComponent("VistaAjustes+Privacidad.swift"), encoding: .utf8)
        #expect(ajustes.contains("PrivacidadAjustesBoton()"))
        #expect(!ajustes.contains("PrivacidadAjustesVista()"))
        #expect(centro.contains("struct PrivacidadAjustesBoton"))
        #expect(centro.contains(".hojaBrida(isPresented: $abierto)"))
        #expect(centro.contains("Button(TextosZona02c.t(\"privacidad.abrir-centro\"))"))
        #expect(!centro.contains("private var directorioCache"))
        #expect(!centro.contains("bytesCache: directorio.map"))
    }

    @Test("El centro de privacidad dice la verdad sobre los favoritos")
    func favoritosConRuta() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        let centro = try String(contentsOf: raiz.appendingPathComponent("VistaAjustes+Privacidad.swift"),
                                encoding: .utf8)
        #expect(!centro.contains("No se guardan favoritos"))
        #expect(centro.contains("rutaFavoritos"))
        #expect(centro.contains("favoritos.json"))
        let catalogo = try String(contentsOf: raiz.appendingPathComponent("Resources/IdiomasZona02c.xcstrings"),
                                  encoding: .utf8)
        #expect(centro.contains("TextosZona02c.t(\"privacidad.favoritos-valor\""))
        #expect(catalogo.contains("solo en tu Mac"))
        #expect(catalogo.contains("Se quitan desde Favoritos"))
    }

    @Test("La lista de contactos es cerrada y no lleva consultas")
    func contactosCerrados() {
        #expect(PresentacionPrivacidad.hosts.map(\.id) == [
            "image.civitai.com", "imagecache.civitai.com", "blobs-b2.civitai.com", PoliticaImagenes.hostX, "enlaces-x",
        ])
        #expect(PresentacionPrivacidad.backend.contains { $0.id == "x" })
        #expect(PresentacionPrivacidad.backend.contains { $0.id == "hf" })
        for contacto in PresentacionPrivacidad.hosts + PresentacionPrivacidad.backend {
            #expect(!contacto.nombre.contains("?"))
            #expect(!contacto.nombre.contains("/"))
        }
    }
}
