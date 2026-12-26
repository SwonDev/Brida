//
//  CoordinadorAccionesAvisos.swift — ejecución única de las acciones
//
//  Desde una notificación o desde el centro, la acción se valida, se consume
//  del buzón una sola vez y se ejecuta con las órdenes que ya existen. Las
//  acciones que no necesitan interfaz (reintentar, recargar, pausar, reanudar,
//  descartar) no activan ni navegan; abrir y repetir sí, porque su resultado es
//  una superficie que la persona tiene que ver. «Repetir» carga la receta en el
//  Estudio sin generar nada: la confirmación sigue siendo el botón Generar.
//

import AppKit
import Foundation
import GestorModelosCore

@MainActor
final class CoordinadorAccionesAvisos {
    private let descargas: AlmacenDescargas
    private let cliente: BackendCliente
    private let registro: RegistroCentroAvisos
    private let abrir: (AccionAvisoPendiente) -> Void
    private let repetir: (AccionAvisoPendiente) async -> Void
    private let seleccionarDescargas: () -> Void
    private let refrescarActividad: () async -> Void
    private let retirar: (String) -> Void

    init(descargas: AlmacenDescargas,
         cliente: BackendCliente,
         registro: RegistroCentroAvisos = RegistroCentroAvisos(),
         abrir: @escaping (AccionAvisoPendiente) -> Void = { _ in },
         repetir: @escaping (AccionAvisoPendiente) async -> Void = { _ in },
         seleccionarDescargas: @escaping () -> Void = {},
         refrescarActividad: @escaping () async -> Void = {},
         retirar: @escaping (String) -> Void = { _ in }) {
        self.descargas = descargas
        self.cliente = cliente
        self.registro = registro
        self.abrir = abrir
        self.repetir = repetir
        self.seleccionarDescargas = seleccionarDescargas
        self.refrescarActividad = refrescarActividad
        self.retirar = retirar
    }

    func procesar(_ accion: AccionAvisoPendiente) async {
        switch accion.accion {
        case .abrir:
            abrir(accion)
        case .repetir:
            await repetir(accion)
        case .reintentar:
            await reintentar(accion)
        case .recargar:
            await recargar(accion)
        case .reparar:
            await reparar(accion)
        case .pausar:
            await descargas.pausarDescarga(id: accion.id)
        case .reanudar:
            await descargas.reanudarDescarga(id: accion.id)
        case .descartar:
            await descartar(accion)
        }
    }

    private func reintentar(_ accion: AccionAvisoPendiente) async {
        if accion.tipo == .descargaFallida {
            if descargas.cola.isEmpty { await descargas.cargarCola() }
            guard let descarga = descargas.cola.first(where: {
                $0.id == accion.id || $0.ident == accion.id
            }) else {
                // La fila ya no está: abrir Descargas es la única salida honesta.
                abrir(accion)
                return
            }
            // Reintentar prepara el plan de `planificar`; no ejecuta `plan
            // ejecutar` sin confirmación.
            await descargas.reintentar(descarga)
            if accion.origen == .centro { seleccionarDescargas() }
            return
        }
        if accion.tipo == .avisoVigilante {
            await ejecutarVigilante(accion.accionVigilante)
            return
        }
        abrir(accion)
    }

    private func recargar(_ accion: AccionAvisoPendiente) async {
        guard let texto = accion.accionVigilante, texto.hasPrefix("recargar:") else {
            abrir(accion)
            return
        }
        await ejecutarVigilante(texto)
    }

    /// El aviso de rutas muertas se repara con la orden tipada `reparar-rutas`; sin
    /// esa acción, abrir Actividad es la salida honesta.
    private func reparar(_ accion: AccionAvisoPendiente) async {
        guard accion.accionVigilante == "reparar-rutas" else {
            abrir(accion)
            return
        }
        await ejecutarVigilante(accion.accionVigilante)
    }

    /// Una sola lectura del prefijo y una sola orden (`avisos reintentar` o
    /// `avisos recargar`): la misma que usa el centro.
    private func ejecutarVigilante(_ accion: String?) async {
        guard let accion, !accion.isEmpty else { return }
        _ = try? await cliente.ejecutarAccionVigilante(accion)
        await refrescarActividad()
    }

    /// Descarta el aviso de un trabajo del centro y, si es un caso agotado,
    /// también en el backend; los chats no se descartan.
    private func descartar(_ accion: AccionAvisoPendiente) async {
        let identificadores = Set([
            NotificacionesBridaMapa.identificador(tipo: accion.tipo, id: accion.id),
            NotificacionesBridaMapa.identificadorResumen(tipo: accion.tipo),
        ])
        for identificador in identificadores {
            registro.descartar(id: identificador)
            retirar(identificador)
        }
        guard let texto = accion.accionVigilante, texto.hasPrefix("reintentar:"),
              let caso = AvisoVigilante.caso(String(texto.dropFirst("reintentar:".count)))
        else { return }
        _ = try? await cliente.descartarAviso(caso: caso)
        await refrescarActividad()
    }
}

/// Consumo único del buzón. `procesar` devuelve `false` si la acción ya se
/// consumió, para que la escena no repita una orden que el arranque ya lanzó.
@MainActor
enum DespachoAccionesAvisos {
    @discardableResult
    static func procesar(_ accion: AccionAvisoPendiente,
                         buzon: BuzonAccionesAvisos = .compartido,
                         coordinador: CoordinadorAccionesAvisos) async -> Bool {
        guard buzon.consumir(accion) else { return false }
        await coordinador.procesar(accion)
        return true
    }

    static func drenar(buzon: BuzonAccionesAvisos = .compartido,
                       coordinador: CoordinadorAccionesAvisos) async {
        for accion in buzon.vaciar() {
            await coordinador.procesar(accion)
        }
    }
}

/// Receta de una generación terminada, sin ejecutar nada. Si el tipo no se
/// puede reutilizar en el Estudio, abre su ficha en Galería.
@MainActor
enum AccionesRepetirAviso {
    static func ejecutar(_ accion: AccionAvisoPendiente,
                         cliente: BackendCliente,
                         estado: EstadoSecciones,
                         estudio: AlmacenEstudio = .compartido,
                         activar: @MainActor () -> Void = {
                             NSApp.activate(ignoringOtherApps: true)
                         }) async {
        guard accion.tipo == .generacionTerminada else { return }
        do {
            let respuesta = try await cliente.generacionesListar(
                ambito: "galeria", jobId: accion.id, limite: 1, textos: true)
            guard let elemento = respuesta.elementos.first(where: { $0.jobId == accion.id }) else {
                abrirGaleria(estado, activar: activar)
                return
            }
            if AlmacenEstudio.reutilizable(elemento) {
                if elemento.tipo == "audio_voz" {
                    await AlmacenEstudioVoz.compartido.cargar()
                } else {
                    await estudio.cargar()
                }
                estudio.aplicar(
                    elemento: elemento,
                    prompt: elemento.textos?.prompt,
                    negativo: elemento.textos?.negativo,
                    letra: elemento.textos?.letra)
                activar()
                if let seccionEstudio = Seccion.todasPorId["estudio"] {
                    estado.seleccionar(seccionEstudio)
                }
            } else {
                abrirGaleria(estado, elemento: elemento, activar: activar)
            }
        } catch {
            abrirGaleria(estado, activar: activar)
        }
    }

    private static func abrirGaleria(_ estado: EstadoSecciones,
                                     elemento: ElementoGaleria? = nil,
                                     activar: @MainActor () -> Void) {
        if let elemento, let pestana = PestanaGaleria.deTipoDeReferencia(elemento.tipo) {
            estado.solicitarControl(
                seccion: "galeria",
                consulta: ReferenciaControlGaleria.consulta(jobId: elemento.jobId),
                pestana: pestana.rawValue)
        }
        activar()
        if let galeria = Seccion.todasPorId["galeria"] {
            estado.seleccionar(galeria)
        }
    }
}
