//
//  FalloCreacionEstudio.swift — una creación que no salió: por qué, y cómo volver a pedirla
//
//  El fallo es de su modalidad y se cuenta en el lienzo. Lo escrito sigue en su cuadro.
//

import Foundation
import GestorModelosCore

struct FalloCreacion: Equatable, Sendable {
    let causa: String
    /// Lo que añade el motor, para «Copiar diagnóstico».
    var detalle: String?
    /// La fila de la cola, si la hay: al pedirla otra vez, la que falló se retira.
    var elemento: UUID?

    init(causa: String, detalle: String? = nil, elemento: UUID? = nil) {
        self.causa = causa
        self.detalle = detalle
        self.elemento = elemento
    }

    init(_ error: any Error, elemento: UUID? = nil) {
        let presentacion = ErrorLegible.presentar(error)
        self.init(causa: presentacion.causa, detalle: presentacion.detalle, elemento: elemento)
    }
}

extension AlmacenEstudio {
    /// Lo que hay que contar en el lienzo de esa modalidad; `nil` si lo último salió, está en marcha o no se ha pedido nada.
    func fallo(en modalidad: ModalidadEstudio) -> FalloCreacion? {
        if let suyo = fallos[modalidad] { return suyo }
        if let errorEnvio, !errorEnvio.isEmpty, modalidadErrorEnvio == modalidad, trabajo.map({ $0.terminado || $0.modalidad != modalidad }) ?? true {
            return FalloCreacion(causa: errorEnvio)
        }
        guard let trabajo, trabajo.modalidad == modalidad, [.fallido, .error].contains(trabajo.estado) else { return nil }
        // Con algo ya hecho elegido, es eso lo que se está mirando.
        if modalidad == .imagen, seleccionGaleria != nil { return nil }
        if modalidad == .video, videoSeleccionado != nil { return nil }
        return FalloCreacion(causa: trabajo.error ?? TextosZona02c.t("estudio.fallo.sin-causa"))
    }

    /// Al mirar algo ya hecho, lo que no salió deja de ocupar el lienzo. En la cola sigue contado.
    func olvidarFallo(de modalidad: ModalidadEstudio) {
        if fallos[modalidad] != nil { fallos[modalidad] = nil }
        if errorEnvio != nil, modalidadErrorEnvio == modalidad { errorEnvio = nil }
    }

    /// Vuelve a pedir lo que hay ahora en el cuadro.
    func reintentar(en modalidad: ModalidadEstudio) async {
        guard !enviando else { return }
        if let elemento = fallos[modalidad]?.elemento { try? retirarElementoColaEstudio(elemento) }
        if let trabajo, trabajo.modalidad == modalidad, trabajo.terminado, trabajo.estado != .completado {
            if let fila = resultadosColaEstudio.first(where: { $0.value.jobId == trabajo.jobId })?.key { try? retirarElementoColaEstudio(fila) }
            self.trabajo = nil
        }
        fallos[modalidad] = nil
        errorEnvio = nil
        // Un fallo al guardar la cola impide pedir nada más: se vuelve a probar.
        errorColaEstudio = nil
        switch modalidad {
        case .imagen: await generar()
        case .video: await generarVideo()
        case .musica: await generarMusica()
        case .sfx: await generarSFX()
        case .audio: await generarAudio()
        case .voz, .texto, .tresD: break
        }
    }

    /// Pide otra vez una fila tal como se pidió. La que no salió se retira: no hay dos cuentas de lo mismo.
    func volverAPedir(_ id: UUID) async throws {
        errorColaEstudio = nil
        if colaEstudio.elemento(id)?.estado == .requiereRevision {
            try await reintentarElementoRevisadoColaEstudio(id)
        } else {
            let modalidad = colaEstudio.elemento(id)?.modalidad.modalidadEstudio
            try await reencolarElementoColaEstudio(id)
            try retirarElementoColaEstudio(id)
            if let modalidad, fallos[modalidad]?.elemento == id { fallos[modalidad] = nil }
        }
    }

    /// Quita de la lista una creación que ya no está en marcha.
    func retirarElementoColaEstudio(_ id: UUID) throws {
        var nueva = colaEstudio
        try nueva.retirar(id)
        try repositorioColaEstudio.guardar(nueva)
        colaEstudio = nueva
        resultadosColaEstudio[id] = nil
        if elementoUrgenteCola == id { elementoUrgenteCola = nil }
    }
}
