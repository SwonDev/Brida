//
//  AlmacenApp+Almacenamiento.swift — desglose real del volumen
//
//  Los datos salen del verbo de solo lectura `modelos-control almacenamiento
//  --json` por el Runner y su allowlist. No hay lectura directa de disco.json,
//  no hay sondeo en reposo y la propuesta de limpieza NO se ejecuta: la app
//  solo la muestra con su nota y el aviso de clones APFS.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Lectura bajo demanda de la sección Almacenamiento. No depende de quien la pide: `Task {}` no hereda la cancelación
    /// del `.task` de SwiftUI, así que cambiar de sección no la deja a medias.
    public func cargarAlmacenamiento() async {
        await Task { await self.leerAlmacenamiento() }.value
    }

    /// Todavía no hay una respuesta de ahora y puede llegar: la lectura está en marcha o por empezar. Si falla o se deja a
    /// medias, ya no se está midiendo nada; las siguientes se hacen con lo que ya se sabía a la vista.
    var midiendoAlmacenamiento: Bool {
        guard almacenamiento.valor != nil else { return almacenamiento.fase == .cargando }
        return almacenamiento.desdeInstantanea && (almacenamiento.refrescando || generacionAlmacenamiento == 0)
    }

    private func leerAlmacenamiento() async {
        generacionAlmacenamiento += 1
        let generacion = generacionAlmacenamiento
        if almacenamiento.valor == nil {
            almacenamiento.fase = .cargando
            almacenamiento.refrescando = false
        } else {
            almacenamiento.refrescando = true
        }
        almacenamiento.errorInstantanea = nil
        almacenamiento.detalle = nil
        // Lectura local y barata; no depende del verbo del backend.
        almacenamientos = LecturaAlmacenamientos.leer(con: lector)
        do {
            let respuesta = try await cliente.almacenamiento()
            guard generacion == generacionAlmacenamiento else { return }
            registrarLectura()
            publicar(respuesta)
            if let trabajo = respuesta.trabajo {
                almacenamiento.refrescando = true
                seguimientoAlmacenamiento = Task { await self.seguirRecalculo(trabajo, generacion: generacion) }
            }
            guardarInstantanea(respuesta, generacion: generacion)
        } catch {
            guard generacion == generacionAlmacenamiento else { return }
            fallarAlmacenamiento(error)
        }
    }

    private func publicar(_ respuesta: RespuestaAlmacenamiento) {
        // Aún sin calcular llega vacío: lo último que se leyó vale más, y sin nada se sigue cargando.
        guard !respuesta.sinCalcular else { return }
        let marca = Self.marca(respuesta.calculado, fuente: "modelos-control almacenamiento")
        almacenamiento.valor = respuesta
        almacenamiento.marca = marca
        almacenamiento.fase = respuesta.volumen == nil
            ? .error(TextosZona02a.t("zona02a.almacenappalmacenamientoswift.001", String(describing: (nombreAlmacenamiento.de))))
            : Self.fase(marca, ahora: ahora())
        confirmarVivo(&almacenamiento)
        MedicionArranque.registrar("datos-listos", seccion: "almacenamiento", origen: "vivo")
    }

    /// Con la lectura caducada el servicio contesta con la anterior y mide de nuevo por su cuenta. Se espera a esa medida:
    /// sin esto, la sección se quedaba con cifras de hace horas. Si `trabajo` cambia, aquel acabó sin dejar ninguna.
    private func seguirRecalculo(_ trabajo: RecalculoAlmacenamiento, generacion: Int) async {
        for _ in 0..<Self.consultasRecalculo {
            do {
                try await Task.sleep(for: pausaRecalculoAlmacenamiento)
                guard generacion == generacionAlmacenamiento else { return }
                let respuesta = try await cliente.almacenamiento()
                guard generacion == generacionAlmacenamiento else { return }
                if let siguiente = respuesta.trabajo {
                    if siguiente == trabajo { continue }
                    break
                }
                publicar(respuesta)
                guardarInstantanea(respuesta, generacion: generacion)
                return
            } catch {
                guard generacion == generacionAlmacenamiento else { return }
                fallarAlmacenamiento(error)
                return
            }
        }
        fallarAlmacenamiento(nil)
    }

    /// Diez minutos: un disco externo con miles de archivos tarda, y cada consulta solo lee lo ya calculado.
    private static var consultasRecalculo: Int { 300 }

    private func guardarInstantanea(_ respuesta: RespuestaAlmacenamiento, generacion: Int) {
        guard respuesta.error == .ninguno, respuesta.volumen != nil, !respuesta.sinCalcular else { return }
        Task {
            let instantanea = await Task.detached(priority: .utility) { InstantaneaAlmacenamiento(respuesta) }.value
            // Si se vació la instantánea mientras se leía, la recarga en vuelo
            // no puede volver a escribirla: el vaciado es definitivo hasta reiniciar.
            guard generacion == generacionAlmacenamiento, let instantanea, !instantaneaBorrada else { return }
            generacionInstantanea += 1
            let generacionEscritura = generacionInstantanea
            let fechaEscritura = ahora()
            let cache = cacheAlmacenamiento
            Task.detached(priority: .utility) {
                try? await cache.escribir(
                    instantanea, ahora: fechaEscritura, generacion: generacionEscritura)
            }
        }
    }

    /// `nil`: el servicio terminó de medir y no dejó nada nuevo.
    private func fallarAlmacenamiento(_ error: Error?) {
        almacenamiento.refrescando = false
        // Una lectura que se dejó a medias no dice nada del disco: se queda lo que había.
        if let error, almacenamiento.valor != nil, Self.esCancelacion(error) { return }
        if case .fallo("sin_elegir", _)? = error as? ErrorBackend {
            // Quien estrena Brida no tiene un disco desconectado: aún no ha elegido ninguno.
            almacenamiento.valor = nil
            almacenamiento.detalle = nil
            almacenamiento.fase = .vacio
            return
        }
        let texto = error.map { Self.textoAlmacenamiento($0, almacenamiento: nombreAlmacenamiento) }
            ?? TextosZona02a.t("zona02a.almacenappalmacenamientoswift.005", nombreAlmacenamiento.enFrase)
        almacenamiento.detalle = error.map { String(describing: $0) }
        if almacenamiento.valor != nil {
            almacenamiento.fase = .obsoleto
            almacenamiento.errorInstantanea = texto
        } else {
            almacenamiento.fase = .error(texto)
        }
    }

    static func textoAlmacenamiento(_ error: Error, almacenamiento: NombreAlmacenamiento = .actual) -> String {
        if let backend = error as? ErrorBackend, case let .fallo(_, mensaje) = backend {
            return mensaje
        }
        if let local = error as? ErrorLocal {
            switch local {
            case .archivoNoLegible, .formatoInvalido:
                return TextosZona02a.t("zona02a.almacenappalmacenamientoswift.002", String(describing: (almacenamiento.de)))
            case .rutaDenegada:
                return TextosZona02a.t("zona02a.almacenappalmacenamientoswift.003")
            case .ausente:
                return TextosZona02a.t("zona02a.almacenappalmacenamientoswift.004", String(describing: (almacenamiento.de)))
            }
        }
        let texto = TextosZona02a.t("zona02a.almacenappalmacenamientoswift.005", almacenamiento.enFrase)
        return error is RunnerError ? "\(texto) \(ErrorLegible.causa(error))" : texto
    }
}
