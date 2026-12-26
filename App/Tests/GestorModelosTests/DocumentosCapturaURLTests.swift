//
//  DocumentosCapturaURLTests — `--documentos-url` solo existe en la captura de una ranura.
//
//  Lo que se protege: que la Brida canónica nunca pega ni lanza una dirección por argumentos
//  de lanzamiento, que en una ranura solo se acepta http://127.0.0.1 (el rechazo que se
//  fotografía) y que sin `--seccion` no hay captura.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Capturas · dirección web de Documentos solo en ranuras", .estadoDePruebaPropio)
struct DocumentosCapturaURLTests {
    private let ranura = "dev.swon.brida.pruebas.4"
    private let canonica = "dev.swon.brida"
    private let url = "http://127.0.0.1:18761/redirige-a-loopback"

    @Test("La app de una ranura recibe la dirección de captura")
    func ranuraRecibeLaDireccion() {
        let argumentos = ["Brida", "--seccion=asistente", "--documentos-url=\(url)"]
        #expect(ArgumentosCaptura.urlDocumentos(en: argumentos, bundle: ranura) == url)
    }

    @Test("La Brida canónica ignora el argumento aunque venga con captura")
    func canonicaLoIgnora() {
        let argumentos = ["Brida", "--seccion=asistente", "--documentos-url=\(url)"]
        #expect(ArgumentosCaptura.urlDocumentos(en: argumentos, bundle: canonica) == nil)
        #expect(ArgumentosCaptura.urlDocumentos(en: argumentos, bundle: nil) == nil)
    }

    @Test("Sin --seccion no hay captura y no se pega nada")
    func sinCaptura() {
        let argumentos = ["Brida", "--documentos-url=\(url)"]
        #expect(ArgumentosCaptura.urlDocumentos(en: argumentos, bundle: ranura) == nil)
    }

    @Test("Solo se admite http://127.0.0.1: otros destinos se ignoran")
    func soloLoopback() {
        let base = ["Brida", "--seccion=asistente"]
        let destinos = [
            "https://ejemplo.com/articulo",
            "http://localhost:18761/x",
            "http://169.254.169.254/latest/meta-data/",
            "file:///etc/hosts",
            "",
        ]
        for destino in destinos {
            #expect(ArgumentosCaptura.urlDocumentos(en: base + ["--documentos-url=\(destino)"], bundle: ranura) == nil,
                    "no debe aceptarse \(destino)")
        }
    }
}
