//
//  AlmacenPrimeraEjecucion.swift — dónde se guardan los modelos
//
//  Mira el Mac y sus discos, propone la biblioteca y guarda las raíces con confirmación. Nada se
//  escribe antes de «Guardar aquí»: cerrar la hoja no deja estado a medias y se puede volver a
//  abrir desde Inicio o Ajustes.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
final class AlmacenPrimeraEjecucion {
    enum Fase: Equatable {
        case inicial, revisando, lista, guardando
        case guardado(String)
        case error(String)
    }

    private(set) var fase: Fase = .inicial
    private(set) var detectado: RespuestaDetectarPrimeraEjecucion?
    private(set) var plan: PlanRaicesPrimeraEjecucion?

    /// Si la persona eligió una biblioteca a mano, una revisión posterior no la sustituye por la propuesta.
    private var planElegidoPorUsuario = false
    private var revision: UInt64 = 0

    @ObservationIgnored private let cliente: BackendCliente
    /// Con el disco del Mac protegido no se ofrece guardar en él.
    let protegerDiscoInterno: Bool

    init(cliente: BackendCliente = BackendCliente(),
         protegerDiscoInterno: Bool = ConfiguracionAlmacenamiento.cargar(
             de: AlmacenamientoConfig.urlConfiguracion).protegerDiscoInterno) {
        self.cliente = cliente
        self.protegerDiscoInterno = protegerDiscoInterno
    }

    private var raicesDetectadas: [RaizPrimeraEjecucion] {
        (detectado?.raices?.actuales ?? []) + (detectado?.raices?.propuesta ?? [])
    }

    var volumenesNoMontados: Set<String> {
        Set(raicesDetectadas.filter { !$0.montado }.compactMap(\.volumen))
    }

    /// Volúmenes de la biblioteca guardada que no están conectados. El aviso se muestra aunque
    /// otra biblioteca conectada permita proponer y guardar un cambio.
    var volumenesGuardadosNoMontados: Set<String> {
        guard detectado?.raices?.origen == "configuracion" else { return [] }
        return Set((detectado?.raices?.actuales ?? [])
            .filter { !$0.montado }
            .compactMap(\.volumen))
    }

    /// Volúmenes sin montar de los que depende el plan que se va a guardar.
    var volumenesNoMontadosDelPlan: Set<String> {
        guard let plan else { return [] }
        let noMontados = volumenesNoMontados
        return Set(plan.rutas.values.compactMap { ruta in
            noMontados.first { ruta == $0 || ruta.hasPrefix($0 + "/") }
        })
    }

    var problemas: [String] {
        var mensajes = plan?.problemas(volumenesNoMontados: volumenesNoMontadosDelPlan) ?? []
        if let disco = detectado?.disco, !disco.escribible {
            mensajes.append(TextosZona02b.texto("zona02b.primeraejecucionalmacenprimeraej.001"))
        }
        return mensajes
    }

    var cambios: [CambioRaizPrimeraEjecucion] {
        plan?.cambios(frente: detectado?.raices?.actuales ?? []) ?? []
    }

    var puedeGuardar: Bool {
        plan != nil && problemas.isEmpty && fase != .revisando && fase != .guardando
    }

    /// Vuelve a mirarlo todo; lo que la persona haya elegido se conserva.
    func revisar() async {
        guard fase != .guardando else { return }
        revision &+= 1
        let solicitud = revision
        fase = .revisando
        do {
            let respuesta = try await cliente.detectarPrimeraEjecucion(ComprobacionPrimeraEjecucion.allCases)
            guard solicitud == revision else { return }
            if respuesta.estado != "ok" {
                fase = .error(TextosZona02b.texto("zona02b.primeraejecucionalmacenprimeraej.003"))
                return
            }
            detectado = detectado?.combinando(con: respuesta) ?? respuesta
            if let propuesta = respuesta.raices?.propuesta, !planElegidoPorUsuario {
                plan = PlanRaicesPrimeraEjecucion(propuesta: propuesta)
            }
            fase = .lista
        } catch {
            guard solicitud == revision else { return }
            fase = .error(TextosZona02b.texto("zona02b.primeraejecucionalmacenprimeraej.004"))
        }
    }

    /// Elige la biblioteca. El backend deriva sus carpetas; solo cambia el plan, nada se escribe.
    func elegirBiblioteca(_ ruta: String) async {
        guard fase != .guardando else { return }
        revision &+= 1
        let solicitud = revision
        fase = .revisando
        do {
            let respuesta = try await cliente.detectarPrimeraEjecucion([.raices, .disco], biblioteca: ruta)
            guard solicitud == revision else { return }
            if respuesta.estado != "ok" {
                fase = .error(TextosZona02b.texto("zona02b.primeraejecucionalmacenprimeraej.005"))
                return
            }
            detectado = detectado?.combinando(con: respuesta) ?? respuesta
            if let propuesta = respuesta.raices?.propuesta {
                plan = PlanRaicesPrimeraEjecucion(propuesta: propuesta)
            }
            planElegidoPorUsuario = true
            fase = .lista
        } catch {
            guard solicitud == revision else { return }
            fase = .error(TextosZona02b.texto("zona02b.primeraejecucionalmacenprimeraej.004"))
        }
    }

    /// Guarda las raíces. Es la única escritura del asistente y solo se ejecuta con el plan validado.
    func guardar() async {
        guard let plan, puedeGuardar else { return }
        revision &+= 1
        let solicitud = revision
        fase = .guardando
        do {
            let respuesta = try await cliente.guardarPrimeraEjecucion(plan)
            guard solicitud == revision else { return }
            if let error = respuesta.error {
                fase = .error(mensajeVisible(error))
                return
            }
            planElegidoPorUsuario = true
            fase = .guardado(respuesta.guardado ?? "")
            NotificationCenter.default.post(name: BaseSegunTroncal.configuracionCambio, object: nil)
            await refrescarTrasGuardar()
            // Los gestores que ya corren siguen con las carpetas de antes: se relanzan ahora si nadie los usa.
            await ArranqueBarraBrida.registrarTareas(cliente: cliente)
        } catch {
            guard solicitud == revision else { return }
            fase = .error(TextosZona02b.texto("zona02b.primeraejecucionalmacenprimeraej.006"))
        }
    }

    /// Relee las raíces guardadas para que el impacto deje de mostrar cambios ya aplicados.
    /// Conserva la fase de guardado y no compite con una acción posterior de la persona.
    private func refrescarTrasGuardar() async {
        revision &+= 1
        let solicitud = revision
        guard let respuesta = try? await cliente.detectarPrimeraEjecucion([.raices]),
              solicitud == revision else { return }
        detectado = detectado?.combinando(con: respuesta) ?? respuesta
    }

    private func mensajeVisible(_ error: ErrorPrimeraEjecucion) -> String {
        switch error.codigo {
        case "volumen_no_montado", "biblioteca": error.mensaje
        case "disco_interno_protegido": TextosZona02c.t("cambio.fallo-protegido")
        case "confirmacion": TextosZona02b.texto("zona02b.primeraejecucionalmacenprimeraej.007")
        default: TextosZona02b.texto("zona02b.primeraejecucionalmacenprimeraej.008")
        }
    }
}
