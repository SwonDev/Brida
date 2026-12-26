//
//  AlmacenApp+Actividad.swift — línea temporal y trabajos
//
//  Todos los eventos llegan redactados del productor. El vigilante se lee del
//  único fichero permitido; la app no abre logs arbitrarios ni interpreta un
//  aviso como una orden. Los trabajos se consultan solo si la persona lo pide.
//

import Foundation
import GestorModelosCore

/// Instantánea de Actividad. Cada bloque conserva su procedencia en `marca`.
public struct ActividadSistema: Sendable, Equatable {
    public internal(set) var eventos: [EventoActividad]
    public let avisos: [AvisoVigilante]
    public let vigilante: DatosVigilante?
    public let marca: MarcaFrescura
    /// Auditoría de herramientas del Asistente: la escribe el servidor de Brida y la lee el mismo lector.
    public var auditoriaAsistente: [RegistroAuditoriaAsistente] = []
}

extension AlmacenApp {
    public func cargarActividad() async {
        // Lo ya leído sigue a la vista mientras llega lo nuevo.
        if actividadSistema.valor == nil { actividadSistema.fase = .cargando }
        actividadSistema.detalle = nil
        do {
            let respuesta = try await cliente.actividad()
            registrarLectura()
            let marcaActividad = Self.marca(respuesta.capturado, fuente: "modelos-control actividad")
            let valor = await Self.componerActividad(respuesta, marca: marcaActividad, lector: lector)
            let avisos = valor.avisos
            actividadSistema.valor = valor
            actividadSistema.marca = marcaActividad
            actividadSistema.fase = valor.eventos.isEmpty && avisos.isEmpty
                ? .vacio : Self.fase(marcaActividad, ahora: ahora())
MedicionArranque.registrar("datos-listos", seccion: "actividad", origen: "vivo")
        } catch {
            actividadSistema.fase = .error(Self.texto(error))
            actividadSistema.detalle = String(describing: error)
        }
    }

    /// Ordenar los eventos y leer los archivos del vigilante y de la auditoría, fuera del hilo principal.
    @concurrent
    private nonisolated static func componerActividad(
        _ respuesta: RespuestaActividad, marca: MarcaFrescura, lector: any LectorArchivosLocales
    ) async -> ActividadSistema {
        let vigilante = try? lector.vigilante()
        var valor = ActividadSistema(
            eventos: eventosSinDuplicados(respuesta.eventos),
            avisos: vigilante?.avisosDetallados ?? [], vigilante: vigilante, marca: marca)
        if PiezasTerminal.deEstaApp != nil {
            do {
                valor.eventos = eventosSinDuplicados(valor.eventos + (try await AgentesCliente().sucesosDeCopias()).compactMap(SucesosTareas.evento))
            } catch {
                // Sin lo de las tareas, lo demás de Actividad sigue valiendo.
            }
        }
        valor.auditoriaAsistente = Array(((try? lector.auditoriaAsistente()) ?? []).reversed())
        return valor
    }

    /// Un refresco (⌘R) vuelve a leer la misma lista: el registro no puede
    /// crecer por leer dos veces. Se conserva un evento por id (el más reciente)
    /// y se ordena reciente-primero. Pura para probarla sin backend.
    nonisolated static func eventosSinDuplicados(_ eventos: [EventoActividad]) -> [EventoActividad] {
        // La fecha de cada evento se lee una vez, no en cada comparación.
        var porId: [String: (evento: EventoActividad, fecha: Date)] = [:]
        for evento in eventos {
            let fecha = FormatoNumeros.parsearFecha(evento.fecha) ?? .distantPast
            if let previo = porId[evento.id], previo.fecha >= fecha { continue }
            porId[evento.id] = (evento, fecha)
        }
        return porId.values.sorted { izquierda, derecha in
            izquierda.fecha == derecha.fecha
                ? izquierda.evento.id < derecha.evento.id : izquierda.fecha > derecha.fecha
        }.map(\.evento)
    }

    /// Consulta puntual de un trabajo conocido. Nunca se lanza al abrir la vista.
    public func consultarTrabajo(jobId: String) async {
        guard Self.esIdTrabajo(jobId) else {
            trabajo.fase = .error(TextosZona02a.t("zona02a.almacenappactividadswift.001"))
            return
        }
        trabajo.fase = .cargando
        trabajo.detalle = nil
        do {
            let respuesta = try await cliente.estadoTrabajo(jobId: jobId)
            registrarLectura()
            trabajo.valor = respuesta
            trabajo.marca = Self.marca(nil, fuente: "modelos-control trabajo estado")
            trabajo.fase = .listo
        } catch {
            trabajo.fase = .error(Self.texto(error))
            trabajo.detalle = String(describing: error)
        }
    }

    /// Cancelación de un trabajo, siempre tras confirmación en la vista.
    public func cancelarTrabajo(jobId: String) async {
        guard Self.esIdTrabajo(jobId) else { return }
        do {
            _ = try await cliente.cancelarTrabajo(jobId: jobId)
            await consultarTrabajo(jobId: jobId)
        } catch {
            trabajo.fase = .error(Self.texto(error))
            trabajo.detalle = String(describing: error)
        }
    }

    private static func esIdTrabajo(_ valor: String) -> Bool {
        let permitidos = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return !valor.isEmpty && valor.count <= 64
            && valor.unicodeScalars.allSatisfy { permitidos.contains($0) }
    }
}
