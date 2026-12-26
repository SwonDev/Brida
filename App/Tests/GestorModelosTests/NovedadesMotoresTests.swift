//
//  NovedadesMotoresTests.swift — descubrimiento `motores-descubrir`
//
//  La fixture es una lectura real de `motores-descubrir --json`, SIN
//  `--refrescar`: nunca instala ni dispara una actualización.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Novedades de motores — `motores-descubrir`", .estadoDePruebaPropio)
struct NovedadesMotoresTests {
    @Test("La fixture real decodifica categorías, recuentos y modalidades")
    func fixtureReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotoresDescubrir.self, "muestra_motores_descubrir")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.instala == false)
        #expect(respuesta.porCategoria["motor_texto"] == 109)
        #expect(respuesta.porCategoria["cliente"] == 32)
        #expect(!respuesta.novedades.isEmpty)
        let primera = try #require(respuesta.novedades.first)
        #expect(primera.categoria == "motor_texto")
        #expect(primera.estrellas == nil)
    }

    @Test("Etiquetas de categoría y estrellas compactas sin inventar ceros")
    func presentacion() {
        #expect(AlmacenNovedadesMotores.etiquetaCategoria("motor_texto") == "Motor de texto")
        #expect(AlmacenNovedadesMotores.etiquetaCategoria("cliente") == "Cliente")
        #expect(AlmacenNovedadesMotores.etiquetaCategoria("otro") == "Otro")
        #expect(AlmacenNovedadesMotores.estrellas(nil) == nil)
        #expect(AlmacenNovedadesMotores.estrellas(0) == nil)
        #expect(AlmacenNovedadesMotores.estrellas(1200) == "1,2 K")
        #expect(AlmacenNovedadesMotores.estrellas(518) == "518")
    }

    @Test("El descubrimiento es una lectura sin stdin")
    func orden() {
        let orden = OrdenBackend.motoresDescubrir
        #expect(orden.argumentos == ["motores-descubrir", "--json"])
        #expect(orden.usaStdinJSON == false)
    }

    @Test("Solo se abre HTTPS con el host exacto de X")
    func enlaceSeguro() {
        #expect(VistaNovedadesMotores.enlaceSeguro("https://x.com/i/status/1") != nil)
        #expect(VistaNovedadesMotores.enlaceSeguro("https://X.COM/i/status/1") != nil)
        #expect(VistaNovedadesMotores.enlaceSeguro("http://x.com/i/status/1") == nil)
        #expect(VistaNovedadesMotores.enlaceSeguro("httpsfoo://x.com/x") == nil)
        #expect(VistaNovedadesMotores.enlaceSeguro("https://x.com.evil.test/x") == nil)
        #expect(VistaNovedadesMotores.enlaceSeguro("https://twitter.com/x") == nil)
        #expect(VistaNovedadesMotores.enlaceSeguro("https://") == nil)
    }

    @Test("La propuesta recibe el ID exacto del catálogo, no un substring")
    func idGestionable() throws {
        let datos = Data(#"{"nombre":"llama.cpp","repo":"otro/repositorio"}"#.utf8)
        let novedad = try JSONDecoder().decode(NovedadMotores.self, from: datos)
        let ninguno: [MotorCatalogo] = []
        #expect(VistaNovedadesMotores.idGestionable(novedad, motores: ninguno) == nil)
    }

    @Test("Una marca vencida no deja «Actualizar» bloqueado")
    func marcaVencidaNoBloquea() throws {
        let ahora = try #require(FormatoNumeros.parsearFecha("2026-11-25 01:00:00"))
        #expect(VistaNovedadesMotores.actualizacionBloqueada("2026-11-25 00:42", ahora: ahora) == false)
        #expect(VistaNovedadesMotores.actualizacionBloqueada("2026-11-25 02:00", ahora: ahora) == true)
        #expect(VistaNovedadesMotores.actualizacionBloqueada(nil, ahora: ahora) == false)
        #expect(VistaNovedadesMotores.actualizacionBloqueada("no es fecha", ahora: ahora) == false)
    }

    @Test("La línea base no avisa del catálogo existente y persiste motores nuevos")
    func registroMotoresNuevos() throws {
        let defaults = DefaultsDePrueba.nuevo()

        func novedad(_ json: String) throws -> NovedadMotores {
            try JSONDecoder().decode(NovedadMotores.self, from: Data(json.utf8))
        }
        let existente = try novedad(#"{"nombre":"Motor existente","repo":"Proveedor/uno","categoria":"motor_texto","ya_gestionado":false}"#)
        let nuevo = try novedad(#"{"nombre":"Motor nuevo","repo":"Proveedor/dos","categoria":"motor_audio","ya_gestionado":false}"#)
        let gestionado = try novedad(#"{"nombre":"Ya instalado","repo":"Proveedor/tres","categoria":"motor_video","ya_gestionado":true}"#)
        let cliente = try novedad(#"{"nombre":"Cliente","repo":"Proveedor/app","categoria":"cliente","ya_gestionado":false}"#)

        let registro = RegistroNovedadesMotores(defaults: defaults)
        #expect(registro.registrar([existente, gestionado, cliente]).isEmpty)
        let avisos = registro.registrar([existente, nuevo, nuevo, gestionado, cliente])
        #expect(avisos.count == 1)
        #expect(avisos.first?.hasPrefix("motor-") == true)
        #expect(registro.registrar([existente, nuevo, gestionado, cliente]).isEmpty)
        #expect(RegistroNovedadesMotores(defaults: defaults).registrar([existente, nuevo]).isEmpty)
    }
}
