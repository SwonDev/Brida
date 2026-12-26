//
//  CopiaDeAlmacen.swift — la copia de los modelos y los datos a otro disco, viva mientras Brida esté abierta
//
//  No depende de la hoja que la pidió: sigue al cerrarla, se retoma sola al abrir Brida o al conectar el disco que
//  faltaba (`CopiaPendiente` recuerda lo pedido) y después ofrece borrar el disco anterior.
//

import AppKit
import GestorModelosCore
import SwiftUI
import os

@MainActor
@Observable
final class CopiaDeAlmacen {
    enum Estado: Equatable {
        case ninguna
        case copiando(hechos: Int, total: Int)
        /// Lo copiado se conserva: sigue al reintentarlo, al conectar el disco que falta o al volver a abrir Brida.
        case parada(motivo: String)
        /// El disco nuevo ya se usa y el anterior conserva sus datos. `enlaces`: los que aún llevan a él.
        case copiada(enlaces: Int)
        case borrando
    }

    enum Aviso: String {
        /// Brida ya usa el disco nuevo; los motores en marcha pasan a él cuando descansan.
        case motores = "cambio.motores-cambian-solos"
        /// La app se abrió sin el disco de sus datos: lo que tiene abierto está vacío y no se guarda en ninguno.
        case reabrir = "cambio.aplicado-reiniciar"
    }

    /// La copia del almacén de esta app. Los paneles con otra configuración (pruebas y capturas) crean la suya.
    static let compartida = CopiaDeAlmacen()

    private(set) var estado = Estado.ninguna
    private(set) var copia: CopiaPendiente?
    /// Lo que falta por hacer cuando la copia termina con la app abierta.
    private(set) var aviso: Aviso?
    private(set) var resultado: String?

    private let destinos: DestinosConfiguracion
    private let detector: any DetectorVolumenes
    private let dispositivoSistema: dev_t?
    private let datosBrida: @MainActor () -> URL
    private let parar = OSAllocatedUnfairLock(initialState: false)
    private var trabajando = false
    private var abiertaSinDatos: Bool?
    /// Se conectó un disco mientras se trabajaba: al acabar se vuelve a mirar, o una copia parada seguiría esperándolo.
    private var hayQueRepasar = false
    private var avisoMontaje: (any NSObjectProtocol)?

    init(destinos: DestinosConfiguracion = AlmacenamientoConfig.destinos,
         detector: any DetectorVolumenes = DetectorVolumenesSistema(), dispositivoSistema: dev_t? = nil,
         datosBrida: @escaping @MainActor () -> URL = { AlmacenBrida.base() }) {
        self.destinos = destinos
        self.detector = detector
        self.dispositivoSistema = dispositivoSistema
        self.datosBrida = datosBrida
    }

    var enCurso: Bool {
        switch estado {
        case .copiando, .borrando: true
        case .ninguna, .parada, .copiada: false
        }
    }

    /// Retoma lo pendiente ahora y cada vez que se conecta un disco.
    func vigilar() {
        guard avisoMontaje == nil else { return }
        avisoMontaje = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.retomar() }
        }
        Task { await retomar() }
    }

    /// Una copia cortada sigue donde quedó; una terminada vuelve a ofrecer el borrado del disco anterior.
    func retomar() async {
        guard !trabajando else { return hayQueRepasar = true }
        await trabajar(repasar)
    }

    /// De uno en uno.
    private func trabajar(_ paso: () async -> Void) async {
        trabajando = true
        defer { trabajando = false }
        parar.withLock { $0 = false }
        if abiertaSinDatos == nil { abiertaSinDatos = datosBrida() == BaseSegunTroncal.inerte }
        await paso()
        while hayQueRepasar {
            hayQueRepasar = false
            await repasar()
        }
    }

    private func repasar() async {
        let destinos = destinos, detector = detector, sistema = dispositivoSistema
        guard let nota = await Self.leer(destinos) else { return poner(.ninguna, nil) }
        switch nota.situacion(destinos) {
        case .porBorrar:
            await terminar(nota)
        case .anulada:
            await retirar(nota)
        case .porCopiar:
            AccesoMontajes.compartido.autorizarDestinos(entre: [nota.plan.volumenRuta] + nota.plan.pares.map(\.origen.path))
            await AccesoMontajes.compartido.precalentar()
            guard let volumen = nota.destino(detector) else { return await esperar(nota, por: CambioTroncal.Error.volumenNoMontado) }
            do {
                let actual = try await Self.aparte {
                    try nota.actualizada(nuevo: volumen, destinos: destinos, detector: detector, dispositivoSistema: sistema)
                }
                await copiar(actual, a: volumen)
            } catch {
                await esperar(nota, por: error)
            }
        }
    }

    func empezar(_ plan: PlanTroncal, a volumen: VolumenMontado, aceptaDiscoInterno: Bool) async {
        guard !trabajando else { return }
        await trabajar {
            let destinos = destinos, detector = detector
            if let previa = await Self.leer(destinos), previa.fase != .copiada,
               !IdentificadorVolumen.mismo(previa.plan.volumenUUID, plan.volumenUUID) {
                await Self.aparte { previa.descartar(destinos, detector: detector) }
            }
            await copiar(CopiaPendiente(plan: plan, aceptaDiscoInterno: aceptaDiscoInterno, destinos: destinos), a: volumen)
        }
    }

    /// Deja de copiar y retira lo que ya había en el disco nuevo: los originales no se han tocado.
    func cancelar() async {
        parar.withLock { $0 = true }
        guard !trabajando, let copia, case .parada = estado else { return }
        await trabajar { await retirar(copia) }
    }

    func borrarOrigen() async {
        guard !trabajando, let copia, case .copiada = estado else { return }
        await trabajar { await borrarOrigen(de: copia) }
    }

    private func borrarOrigen(de copia: CopiaPendiente) async {
        let destinos = destinos, detector = detector, sistema = dispositivoSistema, base = datosBrida()
        estado = .borrando
        resultado = nil
        do {
            let borrado = try await Self.aparte {
                try copia.borrarOrigen(destinos, detector: detector, dispositivoSistema: sistema, baseActiva: base)
            }
            resultado = borrado.restantes.isEmpty
                ? TextosZona02c.t("cambio.borrado-completo", String(borrado.borrados))
                : TextosZona02c.t("cambio.borrado-resumen", String(borrado.borrados), String(borrado.restantes.count))
            poner(.ninguna, nil)
        } catch {
            resultado = AlmacenamientoAjustesModelo.mensaje(alBorrar: error)
            await ofrecerBorrado(copia)
        }
    }

    // MARK: Pasos

    private func copiar(_ pedida: CopiaPendiente, a volumen: VolumenMontado) async {
        guard pedida.plan.espacioSuficiente else {
            return poner(.parada(motivo: TextosZona02c.t("cambio.sin-espacio")), pedida)
        }
        let parar = parar
        resultado = nil
        poner(.copiando(hechos: 0, total: pedida.plan.totalArchivos), pedida)
        // Horas de copia no pueden depender de que el Mac se duerma por inactividad.
        let actividad = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Brida: copia del almacén a otro disco")
        defer { ProcessInfo.processInfo.endActivity(actividad) }
        do {
            let (hecha, _) = try await pedida.mover(
                a: volumen, destinos: destinos, detector: detector, dispositivoSistema: dispositivoSistema,
                cancelada: { parar.withLock { $0 } }
            ) { [weak self] hechos, total in self?.estado = .copiando(hechos: hechos, total: total) }
            aviso = abiertaSinDatos == true ? .reabrir : .motores
            await ofrecerBorrado(hecha)
            NotificationCenter.default.post(name: .almacenamientoConfigActualizada, object: nil)
        } catch CambioTroncal.Error.cancelada {
            await retirar(pedida)
        } catch {
            await esperar(pedida, por: error)
        }
    }

    /// La copia espera. Si lo que falta es un disco, dice cuál: el nuevo o aquel del que salen los datos.
    private func esperar(_ nota: CopiaPendiente, por error: any Error) async {
        guard !parar.withLock({ $0 }) else { return await retirar(nota) }
        let detector = detector
        let falta = await Self.aparte { nota.discoQueFalta(detector) }
        poner(.parada(motivo: falta.map { TextosZona02c.t("cambio.copia-espera-disco", $0) }
            ?? AlmacenamientoAjustesModelo.mensaje(alCopiar: error)), nota)
    }

    private func terminar(_ nota: CopiaPendiente) async {
        let destinos = destinos, detector = detector, sistema = dispositivoSistema
        let hecha = await Self.aparte {
            var nota = nota
            try? nota.darPorCopiada(destinos, detector: detector, dispositivoSistema: sistema)
            return nota
        }
        await ofrecerBorrado(hecha)
    }

    private func ofrecerBorrado(_ hecha: CopiaPendiente) async {
        let destinos = destinos
        poner(.copiada(enlaces: await Self.aparte { hecha.enlacesAlOrigen(destinos).count }), hecha)
    }

    private func retirar(_ nota: CopiaPendiente) async {
        let destinos = destinos, detector = detector
        await Self.aparte { nota.descartar(destinos, detector: detector) }
        poner(.ninguna, nil)
    }

    private func poner(_ nuevo: Estado, _ nota: CopiaPendiente?) {
        estado = nuevo
        copia = nota
    }

    /// Un cambio de disco cortado al guardarse se termina antes de mirar qué hay pendiente.
    private static func leer(_ destinos: DestinosConfiguracion) async -> CopiaPendiente? {
        await aparte {
            guard (try? CompromisoAlmacenamiento.recuperar(diario: destinos.diario)) != nil else { return nil }
            return CopiaPendiente.cargar(destinos)
        }
    }

    /// Todo lo que recorre discos va fuera del hilo principal.
    @concurrent
    private static func aparte<T: Sendable, E: Error>(_ trabajo: @Sendable () throws(E) -> T) async throws(E) -> T {
        try trabajo()
    }
}

/// Lo que la copia tiene que contar, igual en Ajustes y en la hoja de cambio.
struct CopiaDeAlmacenVista: View {
    let copia: CopiaDeAlmacen
    /// Borrar el disco anterior se confirma donde esté la persona: en la hoja, dentro de ella.
    let pedirBorrado: () -> Void

    var body: some View {
        switch copia.estado {
        case .ninguna:
            EmptyView()
        case let .copiando(hechos, total):
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(TextosZona02c.t("almacenamiento.copiando"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                BarraProgreso(fraccion: Double(hechos) / Double(max(total, 1)),
                                tinte: Estilo.acento, etiqueta: TextosZona02c.t("almacenamiento.progreso"))
                ayuda(TextosZona02c.t("cambio.copia-progreso", String(hechos), String(total)))
                cancelar
            }
        case let .parada(motivo):
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                ayuda(motivo, tinte: Estilo.estadoTrabajando)
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02c.t("cambio.seguir-copiando")) { Task { await copia.retomar() } }
                        .buttonStyle(.bridaSecundario)
                    cancelar
                }
            }
        case let .copiada(enlaces):
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                ayuda(TextosZona02c.t("cambio.copia-completa"), tinte: Estilo.estadoActivo)
                if let aviso = copia.aviso { ayuda(TextosZona02c.t(aviso.rawValue)) }
                if enlaces > 0 {
                    ayuda(TextosZona02c.t("cambio.origen-necesario", origen, String(enlaces)))
                } else {
                    ayuda(TextosZona02c.t("cambio.origen-conservado", origen))
                    Button(TextosZona02c.t("cambio.confirmar-borrado-titulo"), action: pedirBorrado)
                        .buttonStyle(.bridaSecundario)
                }
            }
        case .borrando:
            ayuda(TextosZona02c.t("cambio.borrando", origen), tinte: Estilo.estadoTrabajando)
        }
        if let resultado = copia.resultado { ayuda(resultado) }
    }

    private var cancelar: some View {
        Button(TextosZona02c.t("cambio.cancelar-copia")) { Task { await copia.cancelar() } }
            .buttonStyle(.bridaSecundario)
    }

    private var origen: String { AlmacenamientoAjustesModelo.nombreDelOrigen(copia.copia?.plan) }

    private func ayuda(_ texto: String, tinte: Color = Estilo.textoSecundario) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(tinte)
            .fixedSize(horizontal: false, vertical: true)
    }
}
