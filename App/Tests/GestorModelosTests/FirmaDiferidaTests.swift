import Foundation
import Testing
@testable import GestorModelos

/// Opción 2: el almacén de firma se decide en la primera operación real.
/// Mientras la identidad está pendiente, no se escribe nada, así que no se crean
/// claves con la huella «firma-ausente».
@Suite("Decisión diferida del almacén de firma", .estadoDePruebaPropio)
struct FirmaDiferidaTests {
    /// Estado compartido por los dobles de prueba, protegido con un cerrojo.
    nonisolated final class Registro: @unchecked Sendable {
        private let cerrojo = NSLock()
        private(set) var escrituras: [String] = []
        private(set) var fabricaLlamadas = 0
        var identidad: IdentidadCodigoBrida?

        func registrarEscritura(_ slot: String) { cerrojo.lock(); escrituras.append(slot); cerrojo.unlock() }
        func registrarFabrica() { cerrojo.lock(); fabricaLlamadas += 1; cerrojo.unlock() }
        func fijarIdentidad(_ valor: IdentidadCodigoBrida?) { cerrojo.lock(); identidad = valor; cerrojo.unlock() }
        func identidadActual() -> IdentidadCodigoBrida? { cerrojo.lock(); defer { cerrojo.unlock() }; return identidad }
    }

    nonisolated final class AlmacenEspia: AlmacenClaveFirmaBrida, @unchecked Sendable {
        let registro: Registro
        init(registro: Registro) { self.registro = registro }
        func leer(slot: String) throws -> Data? { nil }
        func leerConAutorizacion(slot: String) async throws -> Data? { nil }
        func guardar(_ datos: Data, slot: String) throws { registro.registrarEscritura(slot) }
        func borrar(slot: String) throws {}
    }

    nonisolated final class MotorEspia: MotorCriptograficoFirmaBrida, @unchecked Sendable {
        func generar() throws -> MaterialClaveFirmaBrida { throw ErrorFirmaBrida.claveNoDisponible }
        func recuperar(_ representacion: Data) throws -> MaterialClaveFirmaBrida { throw ErrorFirmaBrida.claveNoDisponible }
        func firmar(_ mensaje: Data, clave: Data) throws -> Data { throw ErrorFirmaBrida.claveNoDisponible }
    }

    private static func diferido(_ registro: Registro) -> ComponentesFirmaDiferidos {
        ComponentesFirmaDiferidos(
            identidad: { registro.identidadActual() },
            fabrica: {
                registro.registrarFabrica()
                return (AlmacenEspia(registro: registro), MotorEspia())
            }
        )
    }

    private static let identidadReal = IdentidadCodigoBrida(
        firma: FirmaEjecutableBrida(
            identificador: "dev.swon.brida", esAdHoc: false,
            hoja: "aa11", valida: true, sellada: .certificado("aa11")
        ),
        huella: "certificado:real"
    )

    @Test func identidadPendienteNoEscribeNadaNiDecideElAlmacen() {
        let registro = Registro()
        let almacen = AlmacenClaveFirmaBridaDiferido(diferido: Self.diferido(registro))
        #expect(throws: ErrorFirmaBrida.self) {
            try almacen.guardar(Data([1]), slot: "clave")
        }
        #expect(registro.escrituras.isEmpty)
        #expect(registro.fabricaLlamadas == 0)
    }

    @Test func primeraOperacionTrasResolverUsaElAlmacenCorrecto() throws {
        let registro = Registro()
        let almacen = AlmacenClaveFirmaBridaDiferido(diferido: Self.diferido(registro))
        #expect(throws: ErrorFirmaBrida.self) { try almacen.guardar(Data([1]), slot: "clave") }

        registro.fijarIdentidad(Self.identidadReal)
        try almacen.guardar(Data([2]), slot: "clave")

        #expect(registro.escrituras == ["clave"])
        #expect(registro.fabricaLlamadas == 1)
    }

    @Test func losComponentesSeResuelvenUnaSolaVez() throws {
        let registro = Registro()
        registro.fijarIdentidad(Self.identidadReal)
        let almacen = AlmacenClaveFirmaBridaDiferido(diferido: Self.diferido(registro))
        try almacen.guardar(Data([1]), slot: "a")
        try almacen.guardar(Data([2]), slot: "b")
        #expect(registro.escrituras == ["a", "b"])
        #expect(registro.fabricaLlamadas == 1)
    }

    @Test func lecturaPendienteEnHiloPrincipalNoEsperaNiResuelve() {
        var esperas = 0
        let resultado = SeleccionAlmacenFirmaBrida.resolverIdentidadResuelta(
            nil, enHiloPrincipal: true
        ) { esperas += 1; return Self.identidadReal }
        #expect(resultado == nil)
        #expect(esperas == 0)
    }

    @Test func lecturaPendienteFueraDelHiloPrincipalEspera() {
        var esperas = 0
        let resultado = SeleccionAlmacenFirmaBrida.resolverIdentidadResuelta(
            nil, enHiloPrincipal: false
        ) { esperas += 1; return Self.identidadReal }
        #expect(resultado?.huella == "certificado:real")
        #expect(esperas == 1)
    }
}
