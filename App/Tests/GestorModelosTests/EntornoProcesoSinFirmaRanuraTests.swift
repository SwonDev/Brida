import Foundation
import Testing
@testable import GestorModelosCore

/// La app nunca reenvía una ruta de firma de ranura al backend. La aceptación de claves de ranura depende de la
/// raíz de datos EFECTIVA del backend, no de una variable. Aunque el entorno de la app traiga `BRIDA_FIRMA_RANURA`
/// (puesta a mano), el hijo no la recibe, con bundle real o de pruebas y con cualquier flag.
@Suite("La app no reenvía firmas de ranura al backend", .estadoDePruebaPropio)
struct EntornoProcesoSinFirmaRanuraTests {
    private let almacen = "/Volumes/VolumenPrueba/DATOS_ANTIGUOS/Brida/builds/ranuras/2/almacen"
    private let base: [String: String] = ["HOME": "/Users/prueba", "PATH": "/usr/bin",
                                          "BRIDA_FIRMA_RANURA": "/Volumes/VolumenPrueba/DATOS_ANTIGUOS/Brida/builds/ranuras/9/almacen"]

    @Test("Bundle real: el entorno del hijo nunca lleva BRIDA_FIRMA_RANURA")
    func bundleRealSinFirma() {
        for argumentos in [["Brida"], ["Brida", "--almacen=" + almacen], ["Brida", "--backend-borrador"],
                           ["Brida", "--render-sin-pantalla=/tmp/x.png"]] {
            let reenvia = EntornoProceso.reenviaPrueba(identificadorBundle: "dev.swon.brida", argumentos: argumentos)
            let entorno = EntornoProceso.construir(desde: base, reenviaPrueba: reenvia)
            #expect(entorno["BRIDA_FIRMA_RANURA"] == nil, "bundle real con \(argumentos)")
        }
    }

    @Test("Bundle de pruebas: tampoco reenvía la variable de firma")
    func bundleDePruebasSinFirma() {
        let argumentos = ["Brida Pruebas 2", "--almacen=" + almacen]
        let reenvia = EntornoProceso.reenviaPrueba(identificadorBundle: "dev.swon.brida.pruebas.2", argumentos: argumentos)
        #expect(reenvia)
        let entorno = EntornoProceso.construir(desde: base, reenviaPrueba: reenvia)
        #expect(entorno["BRIDA_FIRMA_RANURA"] == nil)
    }

    @Test("Con --backend-borrador la app real no reenvía el volumen de pruebas ni una config fuera del árbol de pruebas")
    func backendBorradorNoReenviaVolumenNiConfigAjena() {
        let entorno = EntornoProceso.construir(
            desde: base.merging(["GESTOR_PRUEBA_RAIZ": "/Volumes/VolumenPrueba/AI", "BRIDA_CONFIG_DIR": almacen,
                                 "BRIDA_TMP": "/Volumes/VolumenPrueba/DATOS_ANTIGUOS/Brida/tmp",
                                 "GESTOR_PRUEBA": "/Volumes/VolumenPrueba/DATOS_ANTIGUOS/Brida/tmp/pruebas-gestor/x"]) { $1 },
            reenviaPrueba: EntornoProceso.reenviaPrueba(identificadorBundle: "dev.swon.brida",
                                                        argumentos: ["Brida", "--backend-borrador"]))
        #expect(entorno["GESTOR_PRUEBA_RAIZ"] == nil)
        #expect(entorno["BRIDA_CONFIG_DIR"] == EntornoProceso.configFueraDePrueba)
    }
}
