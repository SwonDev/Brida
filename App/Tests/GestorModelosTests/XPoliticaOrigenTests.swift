//
//  XPoliticaOrigenTests.swift — qué páginas pueden enviar mensajes al puente de captura
//

import Testing
@testable import GestorModelosCore

struct CasoNavegacion: Sendable, CustomTestStringConvertible {
    let host: String
    let esquema: String
    let permitida: Bool

    var testDescription: String { "\(esquema)://\(host) → \(permitida ? "permitida" : "cortada")" }
}

@Suite("X · origen de mensajes del puente", .estadoDePruebaPropio)
struct XPoliticaOrigenTests {
    @Test("Acepta HTTPS desde X y sus subdominios en el marco principal", arguments: [
        "x.com", "www.x.com", "twitter.com", "mobile.twitter.com",
    ])
    func aceptaXHttps(host: String) {
        #expect(PoliticaOrigenX.aceptaMensaje(host: host, esquema: "https", marcoPrincipal: true, permiteMuestraLocal: false))
    }

    @Test("Rechaza hosts que solo se parecen a X", arguments: [
        "x.com.evil.example", "evilx.com", "twitter.com.attacker.example", "",
    ])
    func rechazaImitaciones(host: String) {
        #expect(!PoliticaOrigenX.aceptaMensaje(host: host, esquema: "https", marcoPrincipal: true, permiteMuestraLocal: false))
    }

    @Test("Rechaza HTTP plano aun viniendo de X")
    func rechazaHttpPlano() {
        #expect(!PoliticaOrigenX.aceptaMensaje(host: "x.com", esquema: "http", marcoPrincipal: true, permiteMuestraLocal: false))
    }

    @Test("Rechaza mensajes de iframes, incluso de X")
    func rechazaIframes() {
        #expect(!PoliticaOrigenX.aceptaMensaje(host: "x.com", esquema: "https", marcoPrincipal: false, permiteMuestraLocal: false))
    }

    @Test("La muestra local solo se acepta en el build de pruebas")
    func muestraLocalSoloEnPruebas() {
        #expect(PoliticaOrigenX.aceptaMensaje(host: "", esquema: "file", marcoPrincipal: true, permiteMuestraLocal: true))
        #expect(!PoliticaOrigenX.aceptaMensaje(host: "", esquema: "file", marcoPrincipal: true, permiteMuestraLocal: false))
    }

    @Test("La navegación de la vista solo admite dominios de X, por HTTPS", arguments: [
        CasoNavegacion(host: "x.com", esquema: "https", permitida: true),
        CasoNavegacion(host: "www.x.com", esquema: "https", permitida: true),
        CasoNavegacion(host: "mobile.twitter.com", esquema: "https", permitida: true),
        CasoNavegacion(host: "accounts.google.com", esquema: "https", permitida: false),
        CasoNavegacion(host: "appleid.apple.com", esquema: "https", permitida: false),
        CasoNavegacion(host: "evil.example", esquema: "https", permitida: false),
        CasoNavegacion(host: "x.com.evil.example", esquema: "https", permitida: false),
        CasoNavegacion(host: "evilx.com", esquema: "https", permitida: false),
        CasoNavegacion(host: "", esquema: "https", permitida: false),
        CasoNavegacion(host: "x.com", esquema: "http", permitida: false),
        CasoNavegacion(host: "t.co", esquema: "https", permitida: false),
        CasoNavegacion(host: "", esquema: "about", permitida: true),
        CasoNavegacion(host: "", esquema: "data", permitida: false),
        CasoNavegacion(host: "", esquema: "file", permitida: false),
    ])
    func politicaDeNavegacion(caso: CasoNavegacion) {
        #expect(PoliticaOrigenX.permiteNavegacion(host: caso.host, esquema: caso.esquema, permiteMuestraLocal: false) == caso.permitida)
    }

    @Test("La muestra local solo se navega en el build de pruebas")
    func muestraLocalNavegable() {
        #expect(PoliticaOrigenX.permiteNavegacion(host: "", esquema: "file", permiteMuestraLocal: true))
    }

    @Test("Reconoce los inicios de sesión de Google y Apple solo por HTTPS", arguments: [
        CasoNavegacion(host: "accounts.google.com", esquema: "https", permitida: true),
        CasoNavegacion(host: "appleid.apple.com", esquema: "https", permitida: true),
        CasoNavegacion(host: "idmsa.apple.com", esquema: "https", permitida: true),
        CasoNavegacion(host: "accounts.google.com", esquema: "http", permitida: false),
        CasoNavegacion(host: "google.com", esquema: "https", permitida: false),
        CasoNavegacion(host: "accounts.google.com.evil.example", esquema: "https", permitida: false),
        CasoNavegacion(host: "x.com", esquema: "https", permitida: false),
    ])
    func reconoceLoginDeTerceros(caso: CasoNavegacion) {
        #expect(PoliticaOrigenX.esLoginDeTercero(host: caso.host, esquema: caso.esquema) == caso.permitida)
    }
}
