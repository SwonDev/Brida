//
//  SonidoMac.swift — por dónde suena el Mac y qué apps suenan
//
//  Todo llega por avisos de Core Audio: no se pregunta cada cierto tiempo.
//

import AudioToolbox
import CoreAudio
import Foundation

struct AparatoAudio: Identifiable, Equatable, Sendable {
    /// El identificador que no cambia al desenchufar y volver a enchufar.
    let id: String
    let nombre: String
}

/// Una app con todos sus procesos de audio: un navegador suena desde uno que no es el suyo.
struct AppSonora: Identifiable, Equatable, Sendable {
    let id: String
    let nombre: String
    let ruta: String
    var procesos: [ObjetoAudio]
    var suena: Bool
}

@MainActor
protocol SonidoMac: AnyObject {
    /// Ha cambiado algo de lo que se vigila.
    var alCambiar: (() -> Void)? { get set }
    func vigilar(_ si: Bool)

    var salidas: [AparatoAudio] { get }
    var entradas: [AparatoAudio] { get }
    var salida: String? { get }
    var entrada: String? { get }
    func elegirSalida(_ id: String)
    func elegirEntrada(_ id: String)

    /// De 0 a 1. `nil` si la salida no deja cambiarlo, como muchos monitores.
    var volumen: Float? { get }
    var mudo: Bool? { get }
    func ponerVolumen(_ volumen: Float)
    func ponerMudo(_ si: Bool)

    func apps() -> [AppSonora]
    func mezclar(_ app: AppSonora, salida: String, ganancia: Float, probado: Bool, alCambiar: @escaping @MainActor (FaseMezcla) -> Void) -> any MezclaAudio
}

@MainActor
final class SonidoSistema: SonidoMac {
    var alCambiar: (() -> Void)?
    private var escuchas: [EscuchaAudio] = []
    private var delAparato: [EscuchaAudio] = []
    private var deProcesos: [ObjetoAudio: EscuchaAudio] = [:]
    private let procesos = ProcesosSistemaBarra()
    /// De qué app es cada proceso de audio. No cambia mientras vive.
    private var duenos: [ObjetoAudio: (id: String, nombre: String, ruta: String)?] = [:]

    func vigilar(_ si: Bool) {
        guard si == escuchas.isEmpty else { return }
        guard si else {
            escuchas = []
            delAparato = []
            deProcesos = [:]
            duenos = [:]
            return
        }
        let sistema = ObjetoAudio.sistema
        escuchas = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice].compactMap {
            sistema.escuchar($0) { [weak self] in self?.alCambiar?() }
        }
        escuchas += [
            sistema.escuchar(kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
                self?.escucharAparato()
                self?.alCambiar?()
            },
            sistema.escuchar(kAudioHardwarePropertyProcessObjectList) { [weak self] in
                self?.escucharProcesos()
                self?.alCambiar?()
            },
        ].compactMap { $0 }
        escucharAparato()
        escucharProcesos()
    }

    private func escucharAparato() {
        guard let aparato = porDefecto(kAudioHardwarePropertyDefaultOutputDevice) else { return delAparato = [] }
        delAparato = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute].compactMap {
            aparato.escuchar($0, kAudioObjectPropertyScopeOutput) { [weak self] in self?.alCambiar?() }
        }
    }

    private func escucharProcesos() {
        let ahora = ObjetoAudio.sistema.objetos(kAudioHardwarePropertyProcessObjectList)
        let vivos = Set(ahora)
        deProcesos = deProcesos.filter { vivos.contains($0.key) }
        duenos = duenos.filter { vivos.contains($0.key) }
        for proceso in ahora where deProcesos[proceso] == nil {
            deProcesos[proceso] = proceso.escuchar(kAudioProcessPropertyIsRunningOutput) { [weak self] in self?.alCambiar?() }
        }
    }

    // MARK: Aparatos

    var salidas: [AparatoAudio] { aparatos(kAudioObjectPropertyScopeOutput) }
    var entradas: [AparatoAudio] { aparatos(kAudioObjectPropertyScopeInput) }

    private func aparatos(_ ambito: AudioObjectPropertyScope) -> [AparatoAudio] {
        ObjetoAudio.sistema.objetos(kAudioHardwarePropertyDevices).compactMap { aparato in
            // Los de la propia mezcla son privados y no salen, pero otra app puede dejar los suyos a la vista.
            guard !aparato.objetos(kAudioDevicePropertyStreams, ambito).isEmpty, aparato.numero(kAudioDevicePropertyIsHidden) != 1,
                  let id = aparato.texto(kAudioDevicePropertyDeviceUID), let nombre = aparato.texto(kAudioObjectPropertyName) else { return nil }
            return AparatoAudio(id: id, nombre: nombre)
        }
    }

    private func porDefecto(_ propiedad: AudioObjectPropertySelector) -> ObjetoAudio? {
        ObjetoAudio.sistema.numero(propiedad).flatMap { $0 == kAudioObjectUnknown ? nil : ObjetoAudio(id: $0) }
    }

    var salida: String? { porDefecto(kAudioHardwarePropertyDefaultOutputDevice)?.texto(kAudioDevicePropertyDeviceUID) }
    var entrada: String? { porDefecto(kAudioHardwarePropertyDefaultInputDevice)?.texto(kAudioDevicePropertyDeviceUID) }

    func elegirSalida(_ id: String) { elegir(id, kAudioHardwarePropertyDefaultOutputDevice) }
    func elegirEntrada(_ id: String) { elegir(id, kAudioHardwarePropertyDefaultInputDevice) }

    private func elegir(_ id: String, _ propiedad: AudioObjectPropertySelector) {
        guard let aparato = ObjetoAudio.sistema.objetos(kAudioHardwarePropertyDevices)
            .first(where: { $0.texto(kAudioDevicePropertyDeviceUID) == id }) else { return }
        ObjetoAudio.sistema.poner(aparato.id, propiedad)
    }

    var volumen: Float? {
        porDefecto(kAudioHardwarePropertyDefaultOutputDevice)?
            .decimal(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    }

    var mudo: Bool? {
        porDefecto(kAudioHardwarePropertyDefaultOutputDevice)?.numero(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput).map { $0 != 0 }
    }

    func ponerVolumen(_ volumen: Float) {
        porDefecto(kAudioHardwarePropertyDefaultOutputDevice)?
            .poner(Float32(volumen), kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    }

    func ponerMudo(_ si: Bool) {
        porDefecto(kAudioHardwarePropertyDefaultOutputDevice)?.poner(UInt32(si ? 1 : 0), kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)
    }

    // MARK: Apps

    func apps() -> [AppSonora] {
        var apps: [String: AppSonora] = [:]
        for proceso in ObjetoAudio.sistema.objetos(kAudioHardwarePropertyProcessObjectList) {
            guard let dueno = dueno(proceso) else { continue }
            let suena = proceso.numero(kAudioProcessPropertyIsRunningOutput) == 1
            var app = apps[dueno.id] ?? AppSonora(id: dueno.id, nombre: dueno.nombre, ruta: dueno.ruta, procesos: [], suena: false)
            app.procesos.append(proceso)
            app.suena = app.suena || suena
            apps[dueno.id] = app
        }
        return apps.values.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
    }

    /// La app que responde por ese proceso. Los servicios de macOS y la propia barra no cuentan.
    private func dueno(_ proceso: ObjetoAudio) -> (id: String, nombre: String, ruta: String)? {
        if let sabido = duenos[proceso] { return sabido }
        var dueno: (id: String, nombre: String, ruta: String)?
        if let pid = proceso.pid(kAudioProcessPropertyPID), pid != getpid(), let programa = procesos.reparto([pid: 1], cuantos: 1).first {
            // Lo que no es una app no tiene un nombre que diga nada: va todo junto, como en la vista de los modelos.
            let id = programa.ruta.hasSuffix(".app") ? Bundle(path: programa.ruta)?.bundleIdentifier ?? programa.ruta : Self.enSegundoPlano
            dueno = (id, programa.nombre, programa.ruta)
        }
        duenos[proceso] = .some(dueno)
        return dueno
    }

    static let enSegundoPlano = "en-segundo-plano"

    func mezclar(_ app: AppSonora, salida: String, ganancia: Float, probado: Bool, alCambiar: @escaping @MainActor (FaseMezcla) -> Void) -> any MezclaAudio {
        MezclaApp(procesos: app.procesos, salida: salida, ganancia: ganancia, probado: probado, alCambiar: alCambiar)
    }
}
