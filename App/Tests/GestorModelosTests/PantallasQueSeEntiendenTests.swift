//
//  PantallasQueSeEntiendenTests.swift — lo que se ve de entrada, dicho para cualquiera
//
//  Las palabras que no se pueden enseñar en Ajustes, fichas y descargas, y qué queda a la vista en
//  Cuentas, Proyectos, Estudio y las fichas. Lo que se aparta sigue a un clic.
//

import AppKit
import Foundation
import GestorModelosCore
@testable import GestorModelos
import SwiftUI
import Testing

@Suite("Pantallas que se entienden a la primera", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct PantallasQueSeEntiendenTests {
    // MARK: Palabras

    /// Paneles y hojas que ve cualquiera, por el principio de su clave.
    private static let paneles = [
        "retencion.", "generaciones.", "prometheus.", "recuperacion.", "sonidos.", "ajustes.texto", "ajustes.subtitulo",
        "modo-seguro.", "core.modo-seguro.", "notificaciones.detalle", "privacidad.panel-detalle", "cuentas.panel-", "cuentas.subtitulo",
        "zona02b.hojaplanb2swift.", "zona02a.confirmacionplanvistaswift.", "plan.", "plan-catalogo.", "fh.", "motores.ficha.",
        "motores.pruebas.", "motores.instalacion.", "zona02b.generacionefimeravistaswift.",
        "proyectos.mas-opciones", "inventario.piezas",
    ]

    private static let jerga: [String: String] = [
        "es": #"(?i)\bpt\b|retenci[oó]n|servicio local|sidecar|artefacto|cuantizaci|\bTTL\b|SHA-256|autoarranque|conmuta|\bplan\b|redactad|ocios[ao]|ef[ií]mer|/metrics"#,
        "en": #"(?i)\bpt\b|retention|local service|sidecar|artifact|quantiz|\bTTL\b|SHA-256|autostart|\bplan\b|redacted|idle window|ephemeral|/metrics"#,
        "zh-Hans": #"保留策略|本地服务|构件|量化|TTL|SHA-256|计划|/metrics"#,
    ]

    private static func catalogos() throws -> [(clave: String, textos: [String: String])] {
        let fuentes = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        return try ["GestorModelos/Resources/IdiomasZona02a", "GestorModelos/Resources/IdiomasZona02b",
                    "GestorModelos/Resources/IdiomasZona02c", "GestorModelos/Resources/IdiomasZona02d",
                    "GestorModelosCore/Resources/IdiomasZona02e"].flatMap { ruta in
            let datos = try Data(contentsOf: fuentes.appendingPathComponent(ruta + ".xcstrings"))
            let raiz = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
            let cadenas = try #require(raiz["strings"] as? [String: [String: Any]])
            return cadenas.map { clave, valor in
                let idiomas = valor["localizations"] as? [String: [String: Any]] ?? [:]
                return (clave, idiomas.compactMapValues { ($0["stringUnit"] as? [String: String])?["value"] })
            }
        }
    }

    @Test("Ajustes, las descargas y las fichas no usan palabras de dentro, en ninguno de los tres idiomas")
    func sinJerga() throws {
        let vistos = try Self.catalogos().filter { cadena in Self.paneles.contains { cadena.clave.hasPrefix($0) } }
        #expect(vistos.count > 200)
        var hallazgos: [String] = []
        for (clave, textos) in vistos {
            for (idioma, patron) in Self.jerga {
                let texto = try #require(textos[idioma], "\(clave) sin \(idioma)")
                if texto.range(of: patron, options: .regularExpression) != nil { hallazgos.append("\(clave) [\(idioma)] \(texto)") }
            }
        }
        #expect(hallazgos.isEmpty, "\(hallazgos.sorted().joined(separator: "\n"))")
    }

    // MARK: Proyectos

    private static func pulsar(_ etiqueta: String, en nodo: NSObject, profundidad: Int = 0) -> Bool {
        guard profundidad < 40 else { return false }
        let pulsa = NSSelectorFromString("accessibilityPerformPress")
        if EscenaArbol.texto(nodo, "accessibilityLabel") == etiqueta, nodo.responds(to: pulsa) {
            _ = nodo.perform(pulsa)
            return true
        }
        guard nodo.responds(to: NSSelectorFromString("accessibilityChildren")) else { return false }
        return (nodo.value(forKey: "accessibilityChildren") as? [NSObject] ?? [])
            .contains { pulsar(etiqueta, en: $0, profundidad: profundidad + 1) }
    }

    @Test("Sin proyectos, Proyectos pide un nombre y crear; lo demás está a un clic", .timeLimit(.minutes(15)))
    func proyectosDeEntrada() async throws {
        let escena = EscenaArmazon(seccion: "proyectos")
        defer { escena.cerrar() }
        let crear = TextosZona02b.texto("zona02b.proyectosvistaproyectosswift.051")
        let aparecio = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(120)) {
            escena.host.layoutSubtreeIfNeeded()
            return escena.nodos().contains { $0.rol == "AXButton" && $0.texto == crear }
        }
        #expect(aparecio, "Proyectos debe ofrecer crear aunque no haya proyectos")
        #expect(escena.nodos().count { $0.rol == "AXButton" && $0.texto == crear } == 1)
        let antes = escena.nodos().count
        try #require(Self.pulsar(TextosZona02d.t("proyectos.mas-opciones"), en: escena.host))
        let ampliado = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(120)) {
            escena.host.layoutSubtreeIfNeeded()
            return escena.nodos().count > antes
        }
        #expect(ampliado, "«Más opciones» enseña el resto de los campos")
    }

    // MARK: Estudio

    @Test("Lo que falta para generar se dice debajo de su botón y empieza donde empieza el cuadro", arguments: [CGFloat(480), 900])
    func avisoJuntoAGenerar(ancho: CGFloat) async throws {
        let falta = "Descarga primero el modelo."
        let franja = FranjaCrearEstudio(pregunta: "¿Qué quieres crear?", prompt: .constant(""), etiquetaAccesible: "Crear") {
            Button {} label: { Text("Generar").frame(width: 180, height: Estilo.altoControl) }.buttonStyle(.plain)
        } detalle: {
            Text(falta).font(Estilo.ayuda)
        }
        let escena = EscenaArbol(franja.environment(\.franjaEnElCentro, true), ancho: ancho, alto: 260)
        defer { escena.cerrar() }
        try await escena.asentar()
        let boton = try #require(escena.nodo(etiqueta: "Generar").flatMap(Self.marco))
        let aviso = try #require(escena.descendientes().first {
            EscenaArbol.texto($0, "accessibilityValue") == falta || EscenaArbol.texto($0, "accessibilityLabel") == falta
        }.flatMap(Self.marco))
        #expect(aviso.maxY <= boton.minY && boton.minY - aviso.maxY < 32, "aviso \(aviso), botón \(boton)")
        #expect(abs(aviso.minX - escena.ventana.frame.minX) < 4, "aviso \(aviso), cuadro \(escena.ventana.frame)")
    }

    private static func marco(_ nodo: NSObject) -> NSRect? {
        (nodo.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
    }

    // MARK: Fichas

    private static func resultado(_ encaje: EncajeCatalogo?) throws -> ItemCatalogo {
        let sobre = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito")
        var item = try #require(sobre.items.first)
        item.encaje = encaje
        return item
    }

    @Test("«Chatear» no se ofrece con un modelo que no cabe ni con uno que se baja en otra versión")
    func objetivosSoloSiCabe() throws {
        func encaje(_ json: String) throws -> EncajeCatalogo { try JSONDecoder().decode(EncajeCatalogo.self, from: Data(json.utf8)) }
        #expect(FichaHF.admiteObjetivos(try Self.resultado(nil)))
        #expect(FichaHF.admiteObjetivos(try Self.resultado(encaje(#"{"cabe":true,"razon":"cabe"}"#))))
        #expect(!FichaHF.admiteObjetivos(try Self.resultado(encaje(#"{"cabe":false,"razon":"no_cabe"}"#))))
        #expect(!FichaHF.admiteObjetivos(try Self.resultado(
            encaje(#"{"cabe":false,"razon":"no_cabe","version":{"repo":"org/Modelo-GGUF","bytes":10,"memoria_gib":1.0}}"#))))
    }

    @Test("Las insignias no repiten el nombre, y un modelo de Civitai se llama modelo en los tres idiomas")
    func insigniasQueAportan() {
        let qwen = InsigniasModelo.desde(id: "Qwen/Qwen4-35B-A3B-Q4_K_S-GGUF", nombre: nil)
        #expect(qwen.moe != nil)
        #expect(qwen.sinRepetir("Qwen4 35B-A3B").moe == nil)
        #expect(qwen.sinRepetir("Qwen4 35B-A3B").cuantizacion == qwen.cuantizacion)
        #expect(qwen.sinRepetir("Qwen4").moe == qwen.moe)
        for (idioma, texto) in [("es", "Modelo"), ("en", "Model"), ("zh-Hans", "模型")] {
            #expect(InsigniasCivitai.etiquetaTipo("Checkpoint", locale: Locale(identifier: idioma)).lowercased() == texto.lowercased())
        }
        #expect(InsigniasCivitai.etiquetaTipo("LORA") == "LORA")
    }

    @Test("La ficha solo enseña las medidas de los usos del modelo")
    func medidasDeSusUsos() {
        #expect(FichaModelo.pestanasRendimiento(["texto"]) == [.texto])
        #expect(FichaModelo.pestanasRendimiento(["imagen", "video"]) == [.imagen, .video])
        #expect(FichaModelo.pestanasRendimiento([]) == [.texto])
    }

    @Test("Sin una recomendación de este modelo, su ficha no gasta sitio en decirlo")
    func recomendacionSoloSiLaHay() {
        for vista in [ResumenRecomendacionFicha(repo: "org/a", candidatos: []),
                      ResumenRecomendacionFicha(repo: "org/a", candidatos: [], errorCache: "fallo"),
                      ResumenRecomendacionFicha(repo: "org/a", candidatos: [], cacheCargando: true)] {
            #expect(NSHostingView(rootView: vista).fittingSize.height < 1)
        }
        let cabe = ResumenRecomendacionFicha(repo: "org/a", candidatos: [], cabeAhora: true)
        #expect(NSHostingView(rootView: cabe).fittingSize.height > 10)
    }
}
