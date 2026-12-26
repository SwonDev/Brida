//
//  PermisosRedLocalTests.swift — sin aviso de red local en copias de prueba y al arrancar
//
//  Prueban la política de sondeo de montajes de red sin tocar la red real: la sonda es un doble que sólo
//  cuenta llamadas. Una copia de prueba no sondea salvo `--prueba-red-local`; producción sólo sondea el
//  destino configurado cuando se autoriza al usarlo o abrirlo; un montaje no sondeado queda «sin comprobar».
//

import Darwin
import Foundation
import Synchronization
import Testing
@testable import GestorModelosCore

/// Tabla de montajes fija para las pruebas.
nonisolated private struct TablaPermisos: FuenteMontajes {
    let lista: [EntradaMontaje]
    init(_ lista: [EntradaMontaje]) { self.lista = lista }
    func entradas() -> [EntradaMontaje] { lista }
}

/// Contador de sondeos compartido con el doble `@Sendable`.
nonisolated private final class SondaContada: Sendable {
    private let cuenta = Mutex(0)
    func sumar() { cuenta.withLock { $0 += 1 } }
    var valor: Int { cuenta.withLock { $0 } }
}

/// Detector de volúmenes que sólo devuelve los declarados.
nonisolated private struct DetectorPermisos: DetectorVolumenes {
    let volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}

private let rutaRed = "/Volumes/DatosPrueba"
private let origenRed = "//usuario-prueba@192.0.2.10/DatosPrueba"
private let uuidRed = "red:smbfs://192.0.2.10/datosprueba"

private func tablaConRed() -> TablaPermisos {
    TablaPermisos([
        EntradaMontaje(tipo: "smbfs", puntoMontaje: rutaRed, origen: origenRed,
                       libreBytes: 1_400, totalBytes: 1_980),
        EntradaMontaje(tipo: "apfs", puntoMontaje: "/", origen: "/dev/disk3s1s1"),
    ])
}

@Suite("Política de red local", .estadoDePruebaPropio)
struct PermisosRedLocalTests {

    // MARK: Política por identidad de bundle

    @Test("Producción usa la política diferida; una copia de prueba bloquea salvo --prueba-red-local")
    func politicaPorBundleYArgumentos() {
        #expect(EntornoProceso.bloqueaRedLocal(identificadorBundle: "dev.swon.brida", argumentos: []) == false)
        #expect(EntornoProceso.bloqueaRedLocal(identificadorBundle: "dev.swon.brida.pruebas", argumentos: []) == true)
        #expect(EntornoProceso.bloqueaRedLocal(identificadorBundle: "dev.swon.brida.pruebas.2", argumentos: []) == true)
        // El opt-in explícito desbloquea una copia de prueba.
        #expect(EntornoProceso.bloqueaRedLocal(identificadorBundle: "dev.swon.brida.pruebas",
                                               argumentos: ["--prueba-red-local"]) == false)
    }

    // MARK: Sonda según política

    @Test("Política bloqueada: no se sondea nunca; el montaje de red queda sin comprobar")
    func bloqueadoNoSondea() {
        let sondeos = SondaContada()
        let acceso = AccesoMontajes(fuente: tablaConRed(), sonda: { _, _, _ in sondeos.sumar(); return true },
                                    politica: .bloqueado)
        let entrada = EntradaMontaje(tipo: "smbfs", puntoMontaje: rutaRed, origen: origenRed)
        #expect(acceso.estado(entrada) == .sinComprobar)
        #expect(acceso.rutaAccesible(rutaRed) == false)
        #expect(sondeos.valor == 0)
        // `comprobar` no toca el host: «sin comprobar», no «no montado».
        #expect(VerificacionMontaje.comprobar(ruta: rutaRed, uuidEsperado: uuidRed,
                                              detector: DetectorPermisos(volumenes: []),
                                              dispositivoSistema: dev_t(-1), acceso: acceso) == .sinComprobar)
        #expect(sondeos.valor == 0)
    }

    @Test("Política diferida: sólo se sondea el destino autorizado (uso real), no al consultar")
    func diferidoSoloAutorizado() async {
        let sondeos = SondaContada()
        let acceso = AccesoMontajes(fuente: tablaConRed(), sonda: { _, _, _ in sondeos.sumar(); return true },
                                    ahora: { Date(timeIntervalSince1970: 1_000) }, politica: .diferido)
        let entrada = EntradaMontaje(tipo: "smbfs", puntoMontaje: rutaRed, origen: origenRed)
        // Sin autorizar: sin comprobar y sin tocar el host.
        #expect(acceso.estado(entrada) == .sinComprobar)
        #expect(sondeos.valor == 0)
        // Al autorizar el destino (abrir/usar el almacenamiento), el sondeo se ejecuta y queda accesible.
        acceso.autorizar(ruta: rutaRed)
        await acceso.precalentar()
        #expect(acceso.estado(entrada) == .accesible)
        #expect(acceso.rutaAccesible(rutaRed) == true)
        #expect(sondeos.valor == 1)
    }

    @Test("Política permitida (prueba LAN): sondea el montaje de red")
    func permitidoSondea() async {
        let sondeos = SondaContada()
        let acceso = AccesoMontajes(fuente: tablaConRed(), sonda: { _, _, _ in sondeos.sumar(); return true },
                                    ahora: { Date(timeIntervalSince1970: 1_000) }, politica: .permitido)
        let entrada = EntradaMontaje(tipo: "smbfs", puntoMontaje: rutaRed, origen: origenRed)
        await acceso.precalentar()
        #expect(acceso.estado(entrada) == .accesible)
        #expect(sondeos.valor == 1)
    }

    // MARK: Listado de volúmenes

    @Test("El detector lista el montaje de red no sondeado como «sin comprobar» y sin sonda")
    func detectorListaSinComprobar() {
        let sondeos = SondaContada()
        let acceso = AccesoMontajes(fuente: tablaConRed(), sonda: { _, _, _ in sondeos.sumar(); return true },
                                    politica: .bloqueado)
        let detector = DetectorVolumenesSistema(raiz: URL(fileURLWithPath: "/Volumes"),
                                                leerValores: { _, _ in DatosValoresVolumen(esDirectorio: true, uuid: "x") },
                                                acceso: acceso)
        let montados = detector.montados()
        let red = montados.first { $0.uuid.hasPrefix("red:") }
        #expect(red?.sinComprobar == true)
        #expect(red?.uuid == uuidRed)
        #expect(sondeos.valor == 0)
    }

    @Test("El detector descarta el montaje de red cuyo host no responde (sondeado inaccesible)")
    func detectorDescartaInaccesible() {
        let acceso = AccesoMontajes(fuente: tablaConRed(), sonda: { _, _, _ in false },
                                    ahora: { Date(timeIntervalSince1970: 1_000) }, politica: .permitido)
        let detector = DetectorVolumenesSistema(raiz: URL(fileURLWithPath: "/Volumes"),
                                                leerValores: { _, _ in DatosValoresVolumen(esDirectorio: true, uuid: "x") },
                                                acceso: acceso)
        #expect(detector.montados().contains { $0.uuid.hasPrefix("red:") } == false)
    }

    // MARK: Estado de asignación

    @Test("Una asignación a un montaje de red no comprobado no se anuncia como desconectada")
    func asignacionSinComprobar() {
        let asignacion = AsignacionVolumen(uuid: uuidRed, nombre: "DatosPrueba", ruta: rutaRed)
        let configuracion = ConfiguracionAlmacenamiento(troncal: asignacion)
        let sinComprobar = VolumenMontado(uuid: uuidRed, nombre: "DatosPrueba", ruta: rutaRed,
                                          libreBytes: 0, totalBytes: 0, tipo: "smbfs", externo: true,
                                          sinComprobar: true)
        #expect(configuracion.estadoTroncal(entre: [sinComprobar]) == .sinComprobar(asignacion))
    }

    // MARK: Banda global

    @Test("Un disco principal de red no comprobado no dispara la banda de solo lectura")
    func bandaNoFalsaDesconexion() throws {
        let carpeta = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("permisos-red-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("almacenamiento.json")
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: uuidRed, nombre: "DatosPrueba", ruta: rutaRed)
        try configuracion.codificar().write(to: archivo, options: .atomic)
        // Un detector que conoce el volumen de red sin comprobar; el acceso no sondea.
        let entrada = EntradaMontaje(tipo: "smbfs", puntoMontaje: rutaRed, origen: origenRed)
        let acceso = AccesoMontajes(fuente: TablaPermisos([entrada]), sonda: { _, _, _ in
            Issue.record("la banda no debe sondear la red local")
            return false
        }, politica: .bloqueado)
        let detector = DetectorVolumenesSistema(
            raiz: URL(fileURLWithPath: "/Volumes"),
            leerValores: { _, _ in DatosValoresVolumen(esDirectorio: true, uuid: "x") },
            acceso: acceso)
        // Hoy `volumenEstaMontado` usa su propio detector/AccesoMontajes; probamos la regla pura con `comprobar`:
        // un montaje de red sin comprobar no es «no montado», y por tanto no debe contar como desconectado.
        let estado = VerificacionMontaje.comprobar(ruta: rutaRed, uuidEsperado: uuidRed,
                                                   detector: detector, dispositivoSistema: dev_t(-1),
                                                   acceso: acceso)
        #expect(estado != .noMontado)
    }

    // MARK: Entorno del hijo

    @Test("Una copia de prueba sin opt-in pasa BRIDA_PRUEBAS_SIN_RED_LOCAL=1 al backend")
    func entornoSinRedLocalEnPruebas() {
        let entorno = EntornoProceso.construir(desde: ["HOME": "/Users/prueba"], reenviaPrueba: true,
                                               bloqueaRedLocal: true)
        #expect(entorno["BRIDA_PRUEBAS_SIN_RED_LOCAL"] == "1")
        // Con opt-in (bloquea = false) no viaja.
        let conOptIn = EntornoProceso.construir(desde: ["HOME": "/Users/prueba"], reenviaPrueba: true,
                                                bloqueaRedLocal: false)
        #expect(conOptIn["BRIDA_PRUEBAS_SIN_RED_LOCAL"] == nil)
        // La app de producción nunca lo recibe, aunque `bloquea` sea true por error.
        let produccion = EntornoProceso.construir(desde: ["HOME": "/Users/prueba"], reenviaPrueba: false,
                                                  bloqueaRedLocal: true)
        #expect(produccion["BRIDA_PRUEBAS_SIN_RED_LOCAL"] == nil)
    }
}
