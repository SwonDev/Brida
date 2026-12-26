import Foundation
import GestorModelosCore
import Testing

@Suite("Fusión segura de configuración JSONC", .estadoDePruebaPropio)
struct FusionadorJSONCTests {
    private let campos = [
        CampoJSONC(ruta: ["providers", "brida-local", "name"], valor: .cadena("Brida")),
        CampoJSONC(ruta: ["providers", "brida-local", "baseURL"],
                   valor: .cadena("http://127.0.0.1:8792/v1")),
        CampoJSONC(ruta: ["providers", "brida-local", "apiKey"], valor: .cadena("local")),
    ]

    @Test("Añade claves y conserva comentarios y valores existentes")
    func conservaConfiguracionAjena() throws {
        let original = Data("""
        {
          // Perfil personal del usuario.
          "model": "openai/modelo-propio",
          "tokenPersonal": "secreto-de-prueba",
          "providers": {
            "personal": { "baseURL": "https://api.example.test/v1" }
          }
        }
        """.utf8)

        let resultado = try FusionadorJSONC.fusionar(original: original, campos: campos)
        let texto = try #require(String(data: resultado.contenido, encoding: .utf8))

        #expect(texto.contains("// Perfil personal del usuario."))
        #expect(texto.contains("\"model\": \"openai/modelo-propio\""))
        #expect(texto.contains("\"tokenPersonal\": \"secreto-de-prueba\""))
        #expect(texto.contains("\"personal\": { \"baseURL\": \"https://api.example.test/v1\" }"))
        #expect(texto.contains("127.0.0.1:8792/v1"))
        #expect(resultado.rutasAnadidas.contains(["providers", "brida-local"]))
    }

    @Test("La misma conexión es idempotente y conserva los mismos bytes")
    func operacionIdempotente() throws {
        let primera = try FusionadorJSONC.fusionar(original: nil, campos: campos)
        let segunda = try FusionadorJSONC.fusionar(original: primera.contenido, campos: campos)

        #expect(segunda.contenido == primera.contenido)
        #expect(segunda.rutasAnadidas.isEmpty)
        #expect(segunda.rutasYaPresentes.count == campos.count)
    }

    @Test("Un valor personal en una clave objetivo produce conflicto sin sobrescritura")
    func conflictoNoSobrescribe() throws {
        let original = Data("""
        {
          "providers": {
            "brida-local": { "baseURL": "https://api.example.test/v1" }
          }
        }
        """.utf8)

        #expect(throws: ErrorFusionJSONC.self) {
            try FusionadorJSONC.fusionar(original: original, campos: campos)
        }
        #expect(String(data: original, encoding: .utf8)?.contains("https://api.example.test/v1") == true)
    }

    @Test("Acepta JSONC con coma final y deja un JSONC válido")
    func comaFinal() throws {
        let original = Data("""
        {
          // Preferencia existente
          "telemetry": false,
        }
        """.utf8)
        let resultado = try FusionadorJSONC.fusionar(original: original,
                                                     campos: [CampoJSONC(ruta: ["provider"], valor: .cadena("brida-local"))])
        let texto = try #require(String(data: resultado.contenido, encoding: .utf8))
        #expect(texto.contains("// Preferencia existente"))
        #expect(texto.contains("\"telemetry\": false,"))
        #expect(texto.contains("\"provider\": \"brida-local\""))
    }

    @Test("Deshacer retira el perfil propio y conserva cambios ajenos posteriores")
    func deshacerPerfil() throws {
        let original = Data("""
        {
          // Preferencias personales
          "model": "openai/modelo-propio"
        }
        """.utf8)
        let conectado = try FusionadorJSONC.fusionar(original: original, campos: campos)
        let conCambioAjeno = try FusionadorJSONC.fusionar(
            original: conectado.contenido,
            campos: [CampoJSONC(ruta: ["telemetry"], valor: .booleano(false))]
        )
        let perfil = CampoJSONC(
            ruta: ["providers", "brida-local"],
            valor: .objeto([
                "name": .cadena("Brida"),
                "baseURL": .cadena("http://127.0.0.1:8792/v1"),
                "apiKey": .cadena("local"),
            ])
        )

        let resultado = try FusionadorJSONC.retirar(original: conCambioAjeno.contenido, campos: [perfil])
        let texto = try #require(String(data: resultado.contenido, encoding: .utf8))

        #expect(resultado.rutasRetiradas == [["providers", "brida-local"]])
        #expect(texto.contains("// Preferencias personales"))
        #expect(texto.contains("\"model\": \"openai/modelo-propio\""))
        #expect(texto.contains("\"telemetry\": false"))
        #expect(!texto.contains("brida-local"))
    }

    @Test("Deshacer se detiene si el usuario editó el perfil de Brida")
    func deshacerNoBorraEdicion() throws {
        let conectado = try FusionadorJSONC.fusionar(original: nil, campos: campos)
        let textoConectado = try #require(String(data: conectado.contenido, encoding: .utf8))
        let editado = Data(textoConectado.replacingOccurrences(of: "Brida", with: "Mi proveedor").utf8)
        let perfil = CampoJSONC(
            ruta: ["providers", "brida-local"],
            valor: .objeto([
                "name": .cadena("Brida"),
                "baseURL": .cadena("http://127.0.0.1:8792/v1"),
                "apiKey": .cadena("local"),
            ])
        )

        #expect(throws: ErrorFusionJSONC.self) {
            try FusionadorJSONC.retirar(original: editado, campos: [perfil])
        }
        #expect(String(data: editado, encoding: .utf8)?.contains("Mi proveedor") == true)
    }
}
