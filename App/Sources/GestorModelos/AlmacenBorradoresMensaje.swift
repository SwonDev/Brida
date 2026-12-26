//
//  AlmacenBorradoresMensaje.swift — borradores de mensaje del Asistente y del chat
//
//  El texto que la persona escribe y aún no envía se guarda en disco, con escritura
//  atómica, mientras escribe. Tras una terminación forzada, al abrir la sección se
//  ofrece «Reanudar» (devuelve el texto al campo) o «Descartar» (borra el archivo).
//  Nada se envía solo: el envío lo decide siempre la persona.
//
//  En modo seguro no se lee ni se escribe nada: los borradores quedan intactos hasta
//  salir de ese modo. Mientras haya un borrador sin decidir, un texto nuevo no se
//  guarda, para no pisar el que aún se puede recuperar.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenBorradoresMensaje {
    static let compartido = AlmacenBorradoresMensaje()

    /// Borradores de una terminación anterior que la persona aún no ha decidido.
    private(set) var pendientes: [BorradorMensajeRecuperacion] = []
    /// Aviso visible cuando una escritura no se pudo completar.
    private(set) var aviso: String?
    /// La vista explica por qué las acciones pendientes están bloqueadas.
    var modoSeguroActivo: Bool { modoSeguro() }

    @ObservationIgnored private let registro: AlmacenRecuperacionEstudio
    @ObservationIgnored private let modoSeguro: @Sendable () -> Bool
    @ObservationIgnored private var preparado = false
    @ObservationIgnored private var tareas: [CompositorMensaje: Task<Void, Never>] = [:]

    init(registro: AlmacenRecuperacionEstudio = .compartido,
         modoSeguro: @escaping @Sendable () -> Bool = { ModoSeguro.activoGlobal }) {
        self.registro = registro
        self.modoSeguro = modoSeguro
    }

    /// Primera lectura al mostrar el Asistente: si queda un borrador de una
    /// terminación anterior, se ofrece y se registra. No hace nada en modo seguro y
    /// se repite en la siguiente visita hasta que se pueda leer.
    func preparar() {
        guard !preparado, !modoSeguro() else { return }
        preparado = true
        for compositor in CompositorMensaje.allCases {
            guard let borrador = cargar(compositor) else { continue }
            pendientes.append(borrador)
            registro.registrar(tipo: LineaRegistroRecuperacion.recuperado,
                               modalidad: compositor.rawValue, detalle: resumen(borrador))
        }
    }

    /// Guarda el texto mientras la persona escribe, con una pausa para no escribir
    /// en cada tecla. Un texto vacío retira el borrador.
    func programar(_ compositor: CompositorMensaje, texto: String) {
        guard preparado, !modoSeguro() else { return }
        guard !pendientes.contains(where: { $0.compositor == compositor }) else { return }
        tareas[compositor]?.cancel()
        tareas[compositor] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            self.guardarAhora(compositor, texto: texto)
        }
    }

    /// Escribe (o retira, si el texto está vacío) el borrador de ese compositor ya.
    func guardarAhora(_ compositor: CompositorMensaje, texto: String) {
        guard !modoSeguro() else { return }
        guard !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            borrarArchivo(compositor)
            aviso = nil
            return
        }
        let borrador = BorradorMensajeRecuperacion(compositor: compositor, texto: texto)
        // Un texto por encima del límite de envío no se guarda: no se podría recuperar.
        guard borrador.esValido else {
            tareas[compositor]?.cancel()
            tareas[compositor] = nil
            aviso = TextosZona02a.t("zona02a.almacenborradoresmensajeswift.001")
            return
        }
        do {
            try FileManager.default.createDirectory(at: registro.directorio, withIntermediateDirectories: true)
            try JSONEncoder().encode(borrador).write(to: archivo(compositor), options: .atomic)
            aviso = nil
        } catch {
            aviso = TextosZona02a.t("zona02a.almacenborradoresmensajeswift.002")
        }
    }

    /// «Reanudar»: devuelve el texto para que la vista lo ponga en su campo. El
    /// archivo sigue en disco y se vuelve a escribir al editar.
    func reanudar(_ compositor: CompositorMensaje) -> String? {
        guard !modoSeguro() else {
            aviso = TextosZona02a.t("zona02a.almacenborradoresmensajeswift.003")
            return nil
        }
        guard let borrador = pendientes.first(where: { $0.compositor == compositor }) else { return nil }
        pendientes.removeAll { $0.compositor == compositor }
        return borrador.texto
    }

    /// Reanuda sin perder texto que ya esté escrito en el campo actual.
    func reanudar(_ compositor: CompositorMensaje, conservando textoActual: String) -> String? {
        guard let recuperado = reanudar(compositor) else { return nil }
        let combinado: String
        if textoActual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combinado = recuperado
        } else if recuperado.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combinado = textoActual
        } else {
            combinado = "\(textoActual)\n\n\(recuperado)"
        }
        guardarAhora(compositor, texto: combinado)
        return combinado
    }

    /// «Descartar»: borra el borrador pendiente y lo registra.
    func descartar(_ compositor: CompositorMensaje) {
        guard !modoSeguro() else {
            aviso = TextosZona02a.t("zona02a.almacenborradoresmensajeswift.003")
            return
        }
        guard let borrador = pendientes.first(where: { $0.compositor == compositor }) else { return }
        tareas[compositor]?.cancel()
        tareas[compositor] = nil
        pendientes.removeAll { $0.compositor == compositor }
        borrarArchivo(compositor)
        registro.registrar(tipo: LineaRegistroRecuperacion.descartado,
                           modalidad: compositor.rawValue, detalle: resumen(borrador))
    }

    /// El mensaje se envió: su borrador deja de existir.
    func enviado(_ compositor: CompositorMensaje) {
        guard !pendientes.contains(where: { $0.compositor == compositor }) else { return }
        tareas[compositor]?.cancel()
        borrarArchivo(compositor)
    }

    // MARK: - Disco

    private func archivo(_ compositor: CompositorMensaje) -> URL {
        registro.directorio.appendingPathComponent("borrador-\(compositor.rawValue).json", isDirectory: false)
    }

    /// Lee el borrador; un archivo que no cumple la forma se retira y no se ofrece.
    private func cargar(_ compositor: CompositorMensaje) -> BorradorMensajeRecuperacion? {
        guard let datos = try? Data(contentsOf: archivo(compositor)) else { return nil }
        guard let borrador = try? JSONDecoder().decode(BorradorMensajeRecuperacion.self, from: datos),
              borrador.esValido, borrador.compositor == compositor else {
            borrarArchivo(compositor)
            return nil
        }
        return borrador
    }

    /// Retirar un archivo que no existe no es un fallo: basta con que no quede.
    private func borrarArchivo(_ compositor: CompositorMensaje) {
        try? FileManager.default.removeItem(at: archivo(compositor))
    }

    private func resumen(_ borrador: BorradorMensajeRecuperacion) -> String {
        TextosZona02a.t("zona02a.almacenborradoresmensajeswift.004", String(describing: (ModalidadRecuperacion.nombre(borrador.compositor.rawValue))))
    }
}
