//
//  VolumenRedTests.swift — identificadores y detección de recursos SMB/NFS/AFP/WebDAV.
//

import Foundation
import Darwin
import Synchronization
import Testing
@testable import GestorModelosCore

@Suite("Identificadores de volúmenes de red", .estadoDePruebaPropio)
struct VolumenRedTests {
    @Test("Normaliza host, quita credenciales y deja el recurso SMB/AFP en forma canónica")
    func normalizacionCompartida() {
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//usuario-prueba@192.0.2.10/DatosPrueba")
                == "red:smbfs://192.0.2.10/datosprueba")
        #expect(IdentificadorVolumen.deRed(tipo: "SMBFS",
                                           origen: "//DOMINIO;usuario-prueba@EQUIPOREMOTO.LOCAL/Brida%20Datos")
                == "red:smbfs://equiporemoto.local/brida datos")
        #expect(IdentificadorVolumen.deRed(tipo: "nfs", origen: "//SERVIDOR.LOCAL/export/Modelos")
                == "red:nfs://servidor.local/export/Modelos")
        #expect(IdentificadorVolumen.deRed(tipo: "afpfs", origen: "//usuario@SERVIDOR/Archivo")
                == "red:afpfs://servidor/archivo")
        #expect(IdentificadorVolumen.deRed(tipo: "webdav", origen: "//usuario@SERVIDOR/Documentos")
                == "red:webdav://servidor/Documentos")
    }

    /// Mismos casos que comprueba el backend (`_identificador_de_red`): las dos claves deben coincidir.
    @Test("Paridad con el backend: credenciales fuera, ambiguos rechazados y forma canónica")
    func paridadConBackend() {
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//usuario:clave@Host/Recurso%20A")
                == "red:smbfs://host/recurso a")
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//u:pa/ss@host/share") == nil)
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//host:445/Share")
                == "red:smbfs://host:445/share")
        #expect(IdentificadorVolumen.deRed(tipo: "nfs", origen: "10.0.0.1:/Export/X")
                == "red:nfs://10.0.0.1/Export/X")
        // Puerto no válido, ':' o '@' en el recurso (también escapados) y host vacío: se rechazan.
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//host:99999/share") == nil)
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//host:abc/share") == nil)
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//host/sha:re") == nil)
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//host/sha%40re") == nil)
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//host/mal%zz") == nil)
        // Ninguna forma deja credenciales en el identificador.
        let id = IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//DOM;usuario:secreto@host/Datos") ?? ""
        #expect(!id.contains("secreto") && !id.contains("usuario") && !id.contains("DOM"))
    }

    @Test("Un identificador guardado con la forma antigua casa con el canónico")
    func compatibilidadConLoGuardado() {
        #expect(IdentificadorVolumen.mismo("red:smbfs://192.0.2.10/DatosPrueba", "red:smbfs://192.0.2.10/datosprueba"))
        #expect(IdentificadorVolumen.mismo("red:smbfs://host/Brida%20Datos", "red:smbfs://host/brida datos"))
        #expect(!IdentificadorVolumen.mismo("red:smbfs://host/a", "red:smbfs://host/b"))
        #expect(!IdentificadorVolumen.mismo("red:nfs://host/Export", "red:nfs://host/export"))
        #expect(IdentificadorVolumen.mismo("aabb-ccdd", "AABB-CCDD"))
        #expect(!IdentificadorVolumen.mismo("red:smbfs://host/a", "AABB-CCDD"))
    }

    @Test("La lectura de cadenas C no sale del campo aunque no haya cero final")
    func cadenaCAcotada() {
        var conCero: (CChar, CChar, CChar, CChar) = (65, 66, 0, 67)
        #expect(leerCadenaCString(&conCero) == "AB")
        var sinCero: (CChar, CChar, CChar) = (88, 89, 90)
        #expect(leerCadenaCString(&sinCero) == "XYZ")
    }

    @Test("Solo admite sistemas de archivos de red con un recurso")
    func rechazaTipoYOrigenNoValidos() {
        #expect(IdentificadorVolumen.deRed(tipo: "apfs", origen: "//host/share") == nil)
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//host") == nil)
        #expect(IdentificadorVolumen.deRed(tipo: "smbfs", origen: "//usuario@/share") == nil)
    }

    @Test("El detector parte de la tabla de montajes: red con `red:` y cifras de la tabla, sin leer el volumen")
    @concurrent func detectorDeRed() async throws {
        let raiz = "/Volumes"
        let ruta = raiz + "/DatosPrueba"
        let identificador = "red:smbfs://192.0.2.10/datosprueba"
        let tabla = TablaFija([
            EntradaMontaje(tipo: "smbfs", puntoMontaje: ruta, origen: "//usuario-prueba@192.0.2.10/DatosPrueba",
                           libreBytes: 1_400, totalBytes: 1_980),
            // Fuera de `/Volumes` o no navegable: no es un almacenamiento.
            EntradaMontaje(tipo: "apfs", puntoMontaje: "/System/Volumes/VM", origen: "/dev/disk3s6"),
            EntradaMontaje(tipo: "apfs", puntoMontaje: raiz + "/Oculto", origen: "/dev/disk9s1", navegable: false),
        ])
        let lecturas = Contador()
        let leerValores: ProveedorValoresVolumen = { _, _ in
            lecturas.sumar()
            return DatosValoresVolumen(esDirectorio: true, uuid: "1234-ABCD", nombre: "Otro")
        }
        let acceso = AccesoMontajes(fuente: tabla, sonda: { _, _, _ in true })
        let detector = DetectorVolumenesSistema(raiz: URL(fileURLWithPath: raiz), leerValores: leerValores, acceso: acceso)
        let montados = detector.montados()
        #expect(montados.map(\.uuid) == [identificador])
        #expect(montados.first?.externo == true)
        #expect(montados.first?.tipo == "smbfs")
        #expect(montados.first?.libreBytes == 1_400)
        // El montaje de red no se lee con Foundation: sus cifras vienen de la tabla.
        #expect(lecturas.valor == 0)
    }


    @Test("Tras precalentar, el hilo principal ya ve el volumen de red que responde (Ajustes lo ofrece)")
    @MainActor func precalentarAntesDeLaInterfaz() async {
        let tabla = TablaFija([
            EntradaMontaje(tipo: "smbfs", puntoMontaje: "/Volumes/DatosPrueba", origen: "//usuario-prueba@192.0.2.10/DatosPrueba",
                           libreBytes: 1_400, totalBytes: 1_980),
        ])
        // Reloj fijo: con la suite completa el actor principal puede tardar más de tres vigencias en volver.
        let fijo: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_000) }
        let acceso = AccesoMontajes(fuente: tabla, sonda: { _, _, _ in true }, ahora: fijo)
        // Sin dato previo, el hilo principal no espera: lo da por no accesible.
        #expect(!acceso.rutaAccesible("/Volumes/DatosPrueba"))
        let otro = AccesoMontajes(fuente: tabla, sonda: { _, _, _ in true }, ahora: fijo)
        await otro.precalentar()
        #expect(otro.rutaAccesible("/Volumes/DatosPrueba"))
    }
    @Test("En el hilo principal, un «accesible» de hace más de tres vigencias ya no vale (cable desconectado)")
    @MainActor func accesibleViejoNoValeEnElHiloPrincipal() async {
        let tabla = TablaFija([
            EntradaMontaje(tipo: "smbfs", puntoMontaje: "/Volumes/DatosPrueba", origen: "//usuario-prueba@192.0.2.10/DatosPrueba",
                           libreBytes: 1_400, totalBytes: 1_980),
        ])
        let reloj = Mutex<Date>(Date(timeIntervalSince1970: 1_000))
        let llamadas = Mutex(0)
        // La primera sonda (precalentar) responde al momento; las siguientes tardan más que la prueba, así que
        // lo que ve el hilo principal depende solo de la caché.
        let acceso = AccesoMontajes(fuente: tabla, sonda: { _, _, _ in
            if llamadas.withLock({ $0 += 1; return $0 }) > 1 { Thread.sleep(forTimeInterval: 5) }
            return true
        }, ahora: { reloj.withLock { $0 } })
        await acceso.precalentar()
        #expect(acceso.rutaAccesible("/Volumes/DatosPrueba"))
        reloj.withLock { $0 = $0.addingTimeInterval(15) }   // caducado pero reciente: se conserva
        #expect(acceso.rutaAccesible("/Volumes/DatosPrueba"))
        reloj.withLock { $0 = $0.addingTimeInterval(20) }   // 35 s: más de tres vigencias, ya no vale
        #expect(!acceso.rutaAccesible("/Volumes/DatosPrueba"))
    }

    @Test("Con el host caído no se toca el montaje: ni valores, ni statfs, ni stat; y la sonda se guarda 10 s")
    @concurrent func hostCaidoNoSeToca() async {
        let ruta = "/Volumes/DatosPrueba"
        let tabla = TablaFija([
            EntradaMontaje(tipo: "smbfs", puntoMontaje: ruta, origen: "//usuario-prueba@192.0.2.10/DatosPrueba"),
            EntradaMontaje(tipo: "apfs", puntoMontaje: "/", origen: "/dev/disk3s1s1"),
        ])
        let sondeos = Contador()
        let lecturas = Contador()
        let reloj = Mutex(Date(timeIntervalSince1970: 1_000))
        let acceso = AccesoMontajes(fuente: tabla, sonda: { host, puerto, _ in
            #expect(host == "192.0.2.10" && puerto == 445)
            sondeos.sumar()
            return false
        }, ahora: { reloj.withLock { $0 } })
        let detector = DetectorVolumenesSistema(
            raiz: URL(fileURLWithPath: "/Volumes"),
            leerValores: { url, _ in
                #expect(url.path != ruta, "se leyó el volumen de red con el host caído")
                lecturas.sumar()
                return DatosValoresVolumen(esDirectorio: true, uuid: "AABB-CCDD", nombre: "Macintosh HD")
            },
            acceso: acceso)
        #expect(detector.montados().map(\.ruta) == ["/"])
        #expect(lecturas.valor == 1)
        #expect(!acceso.rutaAccesible(ruta + "/AI/modelos"))
        // `comprobar` se detiene antes de `stat` y de pedir los montados.
        let detectorContado = DetectorContado()
        #expect(VerificacionMontaje.comprobar(ruta: ruta, uuidEsperado: "red:smbfs://192.0.2.10/datosprueba",
                                              detector: detectorContado, acceso: acceso) == .noMontado)
        #expect(detectorContado.llamadas.valor == 0)
        // Tres consultas en la vigencia: un solo sondeo. Pasada la vigencia, otro.
        #expect(sondeos.valor == 1)
        reloj.withLock { $0 = $0.addingTimeInterval(11) }
        _ = acceso.rutaAccesible(ruta)
        #expect(sondeos.valor == 2)
        // Una ruta sin montaje que la contenga no es accesible.
        #expect(!AccesoMontajes(fuente: TablaFija([]), sonda: { _, _, _ in true }).rutaAccesible("/Volumes/X"))
    }

    @Test("Puerto de sondeo por protocolo y explícito si viene en el origen")
    func extremosDeRed() {
        func extremo(_ tipo: String, _ origen: String) -> String? {
            EntradaMontaje(tipo: tipo, puntoMontaje: "/Volumes/X", origen: origen).extremoRed
                .map { "\($0.host):\($0.puerto)" }
        }
        #expect(extremo("smbfs", "//u@192.0.2.10/Datos") == "192.0.2.10:445")
        #expect(extremo("smbfs", "//192.0.2.10:4455/Datos") == "192.0.2.10:4455")
        #expect(extremo("afpfs", "//mac.local/Datos") == "mac.local:548")
        #expect(extremo("nfs", "servidor:/export") == "servidor:2049")
        #expect(extremo("webdav", "https://nube.example/dav") == "nube.example:443")
        #expect(extremo("webdav", "http://nube.example/dav") == "nube.example:80")
        #expect(extremo("smbfs", "//192.0.2.10") == nil)
        #expect(EntradaMontaje(tipo: "apfs", puntoMontaje: "/", origen: "/dev/disk1").esDeRed == false)
    }

    @Test("La tabla real del sistema se lee y contiene «/»")
    func tablaDelSistema() {
        #expect(TablaMontajesSistema().entradas().contains { $0.puntoMontaje == "/" })
    }

    @Test("En el hilo principal no se espera a la sonda: sin dato, «no accesible» y sondeo en segundo plano")
    func hiloPrincipalNoEspera() async throws {
        let sondeos = Contador()
        let acceso = AccesoMontajes(fuente: TablaFija([
            EntradaMontaje(tipo: "smbfs", puntoMontaje: "/Volumes/Lento", origen: "//192.0.2.9/Lento"),
        ]), sonda: { _, _, _ in
            Thread.sleep(forTimeInterval: 0.3)
            sondeos.sumar()
            return true
        }, ahora: { Date(timeIntervalSince1970: 1_000) })  // reloj fijo: la espera real no caduca la caché
        let inicio = Date()
        MainActor.assertIsolated()
        #expect(!acceso.rutaAccesible("/Volumes/Lento"))
        #expect(Date().timeIntervalSince(inicio) < 0.2)
        // Cuando el sondeo de segundo plano termina, la siguiente consulta ya lo sabe.
        _ = await esperarConPlazo(cada: .milliseconds(20)) { acceso.rutaAccesible("/Volumes/Lento") }
        #expect(acceso.rutaAccesible("/Volumes/Lento"))
        #expect(sondeos.valor == 1)
    }

    @Test("Un plazo agotado devuelve nil sin esperar al trabajo colgado")
    @concurrent func plazoAgotado() async {
        // Sin medir tiempos (la suite completa satura los hilos): al volver, el trabajo colgado sigue sin terminar.
        let terminados = Contador()
        let resultado = await conPlazo(0.2) { () -> Bool in
            Thread.sleep(forTimeInterval: 8)
            terminados.sumar()
            return true
        }
        #expect(resultado == nil)
        #expect(terminados.valor == 0)
        #expect(await conPlazo(5) { 7 } == 7)
    }

    @Test("Un UUID local real conserva su valor y un montaje se lista una sola vez")
    func uuidLocalSinCambios() {
        let tabla = TablaFija([
            EntradaMontaje(tipo: "apfs", puntoMontaje: "/Volumes/Disco", origen: "/dev/disk5s1"),
            EntradaMontaje(tipo: "apfs", puntoMontaje: "/Volumes/Disco", origen: "/dev/disk5s1"),
        ])
        let detector = DetectorVolumenesSistema(
            raiz: URL(fileURLWithPath: "/Volumes"),
            leerValores: { _, claves in
                #expect(claves.contains(.isDirectoryKey))
                return DatosValoresVolumen(esDirectorio: true, uuid: "AABB-CCDD", nombre: "Disco")
            },
            acceso: AccesoMontajes(fuente: tabla, sonda: { _, _, _ in true }))
        #expect(detector.montados().map(\.uuid) == ["AABB-CCDD"])
    }
}

nonisolated private struct TablaFija: FuenteMontajes {
    let lista: [EntradaMontaje]
    init(_ lista: [EntradaMontaje]) { self.lista = lista }
    func entradas() -> [EntradaMontaje] { lista }
}

nonisolated private final class Contador: Sendable {
    private let cuenta = Mutex(0)
    func sumar() { cuenta.withLock { $0 += 1 } }
    var valor: Int { cuenta.withLock { $0 } }
}

nonisolated private struct DetectorContado: DetectorVolumenes {
    let llamadas = Contador()
    func montados() -> [VolumenMontado] {
        llamadas.sumar()
        return []
    }
}
