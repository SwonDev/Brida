//
//  RanurasPruebas12Tests.swift — las ranuras 9-12 y el rechazo de 13
//
//  Cubre la ampliación de las ranuras de pruebas de 1-8 a 1-12: bundles,
//  rutas E2E, guardia, cierre de argumento y almacén de X aceptan las nuevas
//  ranuras; la ranura 13 sigue rechazada por las funciones que acotan el rango.
//

import Foundation
import Testing
@testable import GestorModelosCore
@testable import GestorModelos

@Suite("Ranuras 9-12", .estadoDePruebaPropio)
struct RanurasPruebas12Tests {
    private static let prefijo = "dev.swon.brida.pruebas"

    private static func bundle(_ numero: Int) -> String {
        "\(prefijo).\(numero)"
    }

    @Test("GuardiaUI: bundles …pruebas.9–…12 entran; .13 y valores fuera de rango no")
    func guardiaAceptaRanurasNuevas() {
        for n in 9...12 {
            #expect(GuardiaUI.esBundleDePruebas(Self.bundle(n)), "\(Self.bundle(n))")
            #expect(GuardiaUI.revisarDestino(pid: 42, bundleID: Self.bundle(n),
                                             ejecutable: "Brida", pidPropio: 7).permite,
                    "\(Self.bundle(n))")
        }
        for n in [0, 13, 14, 100] {
            #expect(!GuardiaUI.esBundleDePruebas(Self.bundle(n)), "\(Self.bundle(n))")
            #expect(!GuardiaUI.revisarDestino(pid: 42, bundleID: Self.bundle(n),
                                              ejecutable: "Brida", pidPropio: 7).permite,
                    "\(Self.bundle(n))")
        }
    }

    @Test("LectorLocal paraE2E: 13, valores fuera de rango y rutas mal formadas se rechazan (falla cerrado)")
    func lectorRechazaRanuraInexistente() {
        for n in [0, 13, 14, 100] {
            #expect(LectorArchivosLocalesSistema.paraE2E(
                rutaDirectorio: "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/ranuras/\(n)/almacen") == nil, "\(n)")
        }
        // 9-12 están en rango; que devuelvan un lector o nil depende de si su
        // árbol existe en disco en este momento (las ranuras se crean al
        // usarse), así que aquí solo se comprueba el rechazo por forma.
        #expect(LectorArchivosLocalesSistema.paraE2E(
            rutaDirectorio: "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/ranuras/9/otro") == nil)
        #expect(LectorArchivosLocalesSistema.paraE2E(
            rutaDirectorio: "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/ranuras/12/almacen/no-auditoria") == nil)
    }

    @Test("ArranqueHarnessChat directorioDatosE2E: 9-12 acepta la ruta; 13 la rechaza")
    func directorioDatosAceptaRanurasNuevas() {
        let entorno = ["BRIDA_BUILDS": "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds"]
        for n in 9...12 {
            let ruta = "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/ranuras/\(n)/almacen"
            #expect(ModoE2EAsistente.directorioDatosE2E(
                bundle: Self.bundle(n),
                argumentos: ["Brida", "--e2e-directorio-datos=\(ruta)"], entorno: entorno) == ruta, "\(n)")
        }
        let ruta13 = "/volumen-simulado/DATOS_ANTIGUOS/Brida/builds/ranuras/13/almacen"
        #expect(ModoE2EAsistente.directorioDatosE2E(
            bundle: Self.bundle(13),
            argumentos: ["Brida", "--e2e-directorio-datos=\(ruta13)"], entorno: entorno) == nil)
    }

    @Test("ArgumentosCaptura: 9-12 admite el escenario galería/deshacer-fallido; 13 no")
    func escenarioDeshacerFallidoAceptaRanurasNuevas() {
        let argumentos = ["Brida", "--seccion=galeria", "--escenario=deshacer-fallido"]
        for n in 9...12 {
            #expect(ArgumentosCaptura.escenarioDeshacerFallido(
                en: argumentos, bundleID: Self.bundle(n)), "\(n)")
        }
        #expect(!ArgumentosCaptura.escenarioDeshacerFallido(
            en: argumentos, bundleID: Self.bundle(13)))
        #expect(!ArgumentosCaptura.escenarioDeshacerFallido(
            en: argumentos, bundleID: Self.bundle(0)))
    }

    @Test("ExportarClaveBridaPruebas: bundles .9–.12 exportan; .13 no")
    func exportarClaveAceptaRanurasNuevas() {
        for n in 9...12 {
            #expect(ExportarClaveBridaPruebas.esBundleDePruebas(Self.bundle(n)), "\(n)")
        }
        #expect(!ExportarClaveBridaPruebas.esBundleDePruebas(Self.bundle(13)))
        #expect(!ExportarClaveBridaPruebas.esBundleDePruebas(Self.bundle(0)))
        #expect(ExportarClaveBridaPruebas.esBundleDePruebas(Self.prefijo))
        #expect(!ExportarClaveBridaPruebas.esBundleDePruebas(Self.bundle(1)),
                "la ranura 1 empaqueta el bundle sin sufijo")
    }

    @Test("AlmacenWebX: 9-12 deriva su almacén propio; 13 tampoco hereda el histórico")
    func almacenDeXRanurasNuevas() {
        var vistos: [UUID] = []
        for n in 9...12 {
            let identificador = AlmacenWebX.identificador(paraBundle: Self.bundle(n))
            #expect(!AlmacenWebX.esAlmacenDeProduccion(identificador), "\(n)")
            #expect(!vistos.contains(identificador), "\(n)")
            #expect(identificador != AlmacenWebX.identificador(paraBundle: Self.bundle(1)))
            vistos.append(identificador)
        }
        let identificador13 = AlmacenWebX.identificador(paraBundle: Self.bundle(13))
        #expect(!AlmacenWebX.esAlmacenDeProduccion(identificador13))
        #expect(identificador13 != AlmacenWebX.identificador(paraBundle: Self.bundle(12)))
    }
}
