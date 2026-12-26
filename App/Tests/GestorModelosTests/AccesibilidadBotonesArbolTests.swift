// portabilidad: fixture sintético — modelo y motivo de bloqueo inventados para montar la ficha sin backend
//
//  AccesibilidadBotonesArbolTests.swift — botones que VoiceOver alcanza como
//  controles propios en el árbol de accesibilidad real, y no fundidos en la
//  fila que los contiene.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Accesibilidad · botones en el árbol AX", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AccesibilidadBotonesArbolTests {
    @Test("La acción de un dato ausente es un botón con su nombre, no parte de la fila fundida")
    func filaClaveValorConAccion() async throws {
        var pulsada = false
        let vista = FilaClaveValor(
            "Contexto", "—",
            ausente: DatoAusente(causa: "Falta el archivo de contexto.",
                                 accion: (titulo: "Descargar pieza", ejecutar: { pulsada = true })))
        let arbol = ArbolAccesible(vista, ancho: 460, alto: 160)
        defer { arbol.cerrar() }
        let boton = try await arbol.nodo("Descargar pieza")
        #expect(arbol.textos.contains("CONTEXTO, —, Falta el archivo de contexto."),
                "Clave, valor y causa se leen de una vez; se anuncian: \(arbol.textos)")
        ArbolAccesible.pulsar(boton)
        #expect(pulsada)
    }

    @Test("El motivo de un motor bloqueado se lee como texto, junto a su enlace")
    func motivoDelBloqueo() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("bloqueo-\(UUID().uuidString)")
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: carpeta)
        }
        let motivo = "Arquitectura sin soporte https://github.com/ggml-org/llama.cpp/issues/1"
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: carpeta)
        let modelo = ModeloSnapshot(
            idBackend: "org/bloqueado", nombre: "Bloqueado", motor: "mlx", servidorPropio: true, activo: false,
            trabajando: false, ramGib: nil, usuarios: [], contexto: 8_192, vision: false, opcionesContexto: [8_192],
            razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [], motores: ["mlx", "llamacpp"],
            motorElegido: "mlx", tokS: nil, motoresBloqueados: ["llamacpp": motivo, "vllm": "Solo para Linux"])
        let arbol = ArbolAccesible(
            entorno.raiz { FichaModelo(fila: FilaModelo(modelo: modelo, medicion: nil), marca: nil) },
            ancho: 700, alto: 1_800)
        defer { arbol.cerrar() }
        _ = try await arbol.nodo(TextosZona02a.t("zona02a.fichamodeloswift.093"))
        // Un texto se anuncia por su valor; una etiqueta de grupo obligaría a entrar en él.
        #expect(!arbol.nodosPorValor(TextosZona02a.t("zona02a.fichamodeloswift.066", "llama.cpp: \(motivo), vLLM: Solo para Linux")).isEmpty,
                "Se anuncian: \(arbol.textos)")
    }

    private nonisolated final class ProtocoloErrorTemporalImagen: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url,
                  let respuesta = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: respuesta, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    @Test("Una imagen que no carga ofrece Reintentar como acción de VoiceOver")
    func reintentarImagen() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProtocoloErrorTemporalImagen.self]
        let cargador = CargadorImagenes(configuracion: config, disco: nil)
        let url = try #require(URL(string: "https://image.civitai.com/xG1nkqKTMzGDvpLrqFT7WA/no-existe/width=450/muestra.jpeg"))
        let arbol = ArbolAccesible(
            ImagenCivitai(url: url, descripcion: "Muestra")
                .environment(\.cargadorImagenes, cargador)
        )
        defer { arbol.cerrar() }
        let imagen = try await arbol.nodo(TextosZona02d.t("cargador.no-disponible", "Muestra"))
        #expect(ArbolAccesible.acciones(imagen) == [TextosZona02d.t("cargador.reintentar-la-carga-de-la-imagen")])
    }

    @Test("Ninguna expresión con .combine envuelve un control interactivo",
          arguments: ["Sources/GestorModelos", "BarraBrida/Sources/BarraBrida"])
    func combineNoTragaControles(carpeta: String) throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(carpeta)
        let enumerador = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)
        let controles = ["Button", "Menu", "Toggle", "Link", "TextField", "SecureField", "Slider", "Stepper", "Picker",
                         "DesplegableBrida", "CampoBusquedaBrida", "CampoTextoBrida", "InterruptorBrida",
                         "MenuAccionesBrida", "MenuBrida", "SelectorBrida", "FiltroOpcionBrida", "BotonConFocoBrida",
                         "FavoritosBoton", "DescargarOVerFicha", "BotonCopiarCivitai", "BotonInstalarLoQueFalta",
                         "BotonIconoBarra", "CasillaBarra", "SelectorBarra", "BotonAtajoBarra", "CampoBusquedaBarra",
                         "DeslizadorBarra", "InterruptorBarra"]
        let patron = try NSRegularExpression(pattern: "\\b(" + controles.joined(separator: "|") + ")\\b")
        let raicesInteractivas: Set<String> = ["Button", "Menu", "Toggle", "Link"]
        var infractores: [String] = []
        while let url = enumerador?.nextObject() as? URL {
            guard url.pathExtension == "swift",
                  let codigo = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var busqueda = codigo.startIndex
            while let rango = codigo.range(of: ".accessibilityElement(children: .combine)", range: busqueda..<codigo.endIndex) {
                let inicio = inicioExpresion(en: codigo, antesDe: rango.lowerBound)
                var expresion = codigo[inicio..<rango.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                for prefijo in ["return ", "try await ", "await "] where expresion.hasPrefix(prefijo) {
                    expresion = String(expresion.dropFirst(prefijo.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let raizToken = expresion.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
                    .first.map(String.init) ?? ""
                if !raicesInteractivas.contains(raizToken) {
                    let rangoExp = NSRange(expresion.startIndex..., in: expresion)
                    if let hallazgo = patron.firstMatch(in: expresion, range: rangoExp),
                       let r = Range(hallazgo.range, in: expresion) {
                        let linea = codigo[..<rango.lowerBound].filter { $0 == "\n" }.count + 1
                        infractores.append("\(url.lastPathComponent):\(linea): .combine sobre \(expresion[r])")
                    }
                }
                busqueda = rango.upperBound
            }
        }
        #expect(infractores.isEmpty, "\(infractores)")
    }

    /// Principio de la expresión a la que se aplica el modificador que empieza en «fin».
    private func inicioExpresion(en codigo: String, antesDe fin: String.Index) -> String.Index {
        var i = fin
        while i > codigo.startIndex {
            let anterior = codigo[codigo.index(before: i)]
            if anterior == " " || anterior == "\t" || anterior == "\n" {
                i = codigo.index(before: i)
            } else {
                break
            }
        }
        var profundidad = 0
        var j = i
        while j > codigo.startIndex {
            let idx = codigo.index(before: j)
            let c = codigo[idx]
            if c == ")" || c == "]" || c == "}" {
                profundidad += 1
            } else if c == "(" || c == "[" || c == "{" {
                if profundidad == 0 {
                    if c == "(" || c == "[" { return j }
                } else {
                    profundidad -= 1
                }
            } else if c == "\n" && profundidad == 0 {
                let siguiente = codigo[j...]
                let finLinea = siguiente.firstIndex(of: "\n") ?? codigo.endIndex
                let linea = siguiente[j..<finLinea].trimmingCharacters(in: .whitespaces)
                if linea.hasPrefix(".") || linea.hasPrefix(",") || linea.hasPrefix("?") || linea.hasPrefix(":") {
                    j = idx
                    continue
                }
                return j
            } else if c == ";" && profundidad == 0 {
                return j
            }
            j = idx
        }
        return j
    }
}
