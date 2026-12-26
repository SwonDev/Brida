import Foundation
import Testing
@testable import GestorModelos

/// La lectura de la identidad de firma no puede esperar en el hilo principal. Se
/// prueba la decisión pura `resolverIdentidad`, que es la que usa
/// `identidadCodigo()`. Limitación: no se comprueba desde qué hilo llaman las
/// vistas; eso requiere instrumentación de la app.
@Suite("Lectura de la identidad de firma sin esperar en el hilo principal", .estadoDePruebaPropio)
struct IdentidadArranqueTests {
    private static let identidad = IdentidadCodigoBrida(
        firma: FirmaEjecutableBrida(
            identificador: "dev.swon.brida", esAdHoc: false,
            hoja: "aa11", valida: true, sellada: .certificado("aa11")
        ),
        huella: "certificado:prueba"
    )

    @Test func valorDisponibleSeUsaSinEsperar() {
        var esperas = 0
        let resultado = SeleccionAlmacenFirmaBrida.resolverIdentidad(
            Self.identidad, enHiloPrincipal: true
        ) { esperas += 1; return nil }
        #expect(resultado.huella == "certificado:prueba")
        #expect(esperas == 0)
    }

    @Test func hiloPrincipalSinValorDevuelveAusenteSinEsperar() {
        var esperas = 0
        let resultado = SeleccionAlmacenFirmaBrida.resolverIdentidad(
            nil, enHiloPrincipal: true
        ) { esperas += 1; return Self.identidad }
        #expect(resultado.huella == IdentidadCodigoBrida.ausente.huella)
        #expect(esperas == 0)
    }

    @Test func fueraDelHiloPrincipalEsperaYUsaElResultado() {
        var esperas = 0
        let resultado = SeleccionAlmacenFirmaBrida.resolverIdentidad(
            nil, enHiloPrincipal: false
        ) { esperas += 1; return Self.identidad }
        #expect(resultado.huella == "certificado:prueba")
        #expect(esperas == 1)
    }

    @Test func fueraDelHiloPrincipalSinResultadoFallaCerrado() {
        let resultado = SeleccionAlmacenFirmaBrida.resolverIdentidad(
            nil, enHiloPrincipal: false
        ) { nil }
        #expect(resultado.huella == IdentidadCodigoBrida.ausente.huella)
        #expect(resultado.firma.esIdentidadEstable == false)
    }

    @Test func precalentarNoBloqueaAlLlamador() {
        let inicio = Date()
        SeleccionAlmacenFirmaBrida.precalentarIdentidadCodigo()
        #expect(Date().timeIntervalSince(inicio) < 0.05)
    }

    /// Si el cálculo de precalentamiento sigue pendiente, la identidad usada para
    /// decidir el almacén se calcula en la llamada actual, sin esperar una señal
    /// ajena ni tomar «ausente» como resultado provisional.
    @Test func identidadDeterministaNoDependeDelPrecalentamientoPendiente() {
        let precalentamientoIniciado = DispatchSemaphore(value: 0)
        let liberarPrecalentamiento = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            precalentamientoIniciado.signal()
            liberarPrecalentamiento.wait()
        }
        precalentamientoIniciado.wait()

        let resultado = SeleccionAlmacenFirmaBrida.resolverIdentidadDeterminista(nil) {
            Self.identidad
        }
        liberarPrecalentamiento.signal()

        #expect(resultado.huella == "certificado:prueba")
    }

    /// La ruta real de decisión usa el mismo resolvedor, sin un timeout que
    /// convierta una verificación de firma lenta en «ausente».
    @Test func identidadDeterministaNoFallaPorSuperarDosSegundos() {
        let resultado = SeleccionAlmacenFirmaBrida.resolverIdentidadDeterminista(nil) {
            Thread.sleep(forTimeInterval: 2.1)
            return Self.identidad
        }
        #expect(resultado.huella == "certificado:prueba")
    }

    /// Tras esperar, la lectura sin espera de la UI ya encuentra el valor real y no «ausente».
    @Test func identidadDeterministaDejaLaLecturaDeLaUIResuelta() {
        SeleccionAlmacenFirmaBrida.precalentarIdentidadCodigo()
        let esperada = SeleccionAlmacenFirmaBrida.identidadCodigoDeterminista()
        #expect(esperada.huella != IdentidadCodigoBrida.ausente.huella)
        #expect(SeleccionAlmacenFirmaBrida.identidadCodigo().huella == esperada.huella)
        #expect(SeleccionAlmacenFirmaBrida.firmaEnEjecucion().identificador == esperada.firma.identificador)
    }
}
