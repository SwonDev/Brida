//
//  CopiaPendiente.swift — un cambio de disco que sobrevive a que se cierre Brida
//
//  Copiar los modelos puede llevar horas. Lo que se pidió se anota en este Mac, junto a la configuración: al abrir la
//  app, una copia cortada sigue sola donde quedó y, cuando termina, el disco nuevo entra en uso. Después la nota
//  sirve para borrar el origen, que siempre lo decide la persona y también se puede repetir si se corta.
//

import Darwin
import Foundation

public struct CopiaPendiente: Codable, Equatable, Sendable {
    public enum Fase: String, Codable, Sendable {
        case copiando
        /// El disco nuevo ya está en uso; el origen sigue ahí.
        case copiada
        /// Se canceló sin el disco delante: falta retirar de él lo copiado.
        case cancelada
    }

    public private(set) var fase = Fase.copiando
    public private(set) var plan: PlanTroncal
    public let aceptaDiscoInterno: Bool
    /// El almacén que había al pedirla: si ya es otro, la copia no viene a cuento.
    let troncalPrevio: AsignacionVolumen?
    let bibliotecaPrevia: String?

    /// Qué hacer con la nota según lo que haya configurado ahora.
    public enum Situacion: Equatable, Sendable {
        case porCopiar
        case porBorrar
        /// Se eligió otro almacén después de pedirla.
        case anulada
    }

    public init(plan: PlanTroncal, aceptaDiscoInterno: Bool, destinos: DestinosConfiguracion) {
        self.plan = plan
        self.aceptaDiscoInterno = aceptaDiscoInterno
        troncalPrevio = ConfiguracionAlmacenamiento.cargar(de: destinos.almacenamiento).troncal
        bibliotecaPrevia = RaicesBackend.claves(en: destinos.raices)["nvme"]
    }

    public static func cargar(_ destinos: DestinosConfiguracion) -> CopiaPendiente? {
        (try? Data(contentsOf: destinos.copia)).flatMap { try? JSONDecoder().decode(CopiaPendiente.self, from: $0) }
    }

    func guardar(_ destinos: DestinosConfiguracion) throws {
        try FileManager.default.createDirectory(at: destinos.copia.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CompromisoAlmacenamiento.escribirPrivado(JSONEncoder().encode(self), en: destinos.copia)
    }

    public static func olvidar(_ destinos: DestinosConfiguracion) { unlink(destinos.copia.path) }

    public func situacion(_ destinos: DestinosConfiguracion) -> Situacion {
        if fase == .cancelada { return .anulada }
        let troncal = ConfiguracionAlmacenamiento.cargar(de: destinos.almacenamiento).troncal
        let biblioteca = RaicesBackend.claves(en: destinos.raices)["nvme"]
        let modelos = RaizModelos.modelos(raizVolumen: plan.volumenRuta, carpetaPersonal: destinos.carpetaPersonal)?.path
        if IdentificadorVolumen.mismo(troncal?.uuid ?? "", plan.volumenUUID), biblioteca == modelos {
            // El disco nuevo se confirma con todo ya en su sitio: si queda algo provisional, lo eligió otro cambio.
            let aMedias = plan.pares.contains { MigracionAlmacenamiento.tipo(de: $0.provisional) != nil }
            return fase == .copiando && aMedias ? .anulada : .porBorrar
        }
        return fase == .copiando && troncal?.uuid == troncalPrevio?.uuid && biblioteca == bibliotecaPrevia ? .porCopiar : .anulada
    }

    /// El disco nuevo, si está conectado.
    public func destino(_ detector: any DetectorVolumenes) -> VolumenMontado? { destino(entre: detector.montados()) }

    private func destino(entre montados: [VolumenMontado]) -> VolumenMontado? {
        montados.first { IdentificadorVolumen.mismo($0.uuid, plan.volumenUUID) && !$0.sinComprobar }
    }

    /// El nombre del disco que hay que conectar para seguir: el nuevo o aquel del que salen los datos.
    public func discoQueFalta(_ detector: any DetectorVolumenes) -> String? {
        let montados = detector.montados()
        guard destino(entre: montados) != nil else { return plan.volumenNombre }
        for par in plan.pares {
            do { try CambioTroncal.exigirOrigen(par, montados: montados) } catch CambioTroncal.Error.origenNoMontado(let disco) { return disco } catch { continue }
        }
        return nil
    }

    // MARK: Copiar, reanudar y borrar

    /// Copia y pone el disco nuevo en uso. Es el mismo camino la primera vez y al reanudar.
    /// Devuelve la nota, ya `copiada`, y la configuración que quedó guardada.
    @concurrent
    public func mover(a nuevo: VolumenMontado, destinos: DestinosConfiguracion, detector: any DetectorVolumenes,
                      dispositivoSistema: dev_t? = nil, cancelada: @Sendable @escaping () -> Bool = { false },
                      progreso: @MainActor @Sendable @escaping (Int, Int) -> Void) async throws
        -> (copia: CopiaPendiente, configuracion: ConfiguracionAlmacenamiento) {
        var copia = self
        try copia.guardar(destinos)
        copia.plan = try await CambioTroncal.ejecutar(
            plan, volumenUUID: nuevo.uuid, detector: detector, dispositivoSistema: dispositivoSistema,
            aceptaDiscoInterno: aceptaDiscoInterno, cancelada: cancelada, progreso: progreso)
        // El plan que se borrará después es el de lo copiado: se anota antes de que el disco nuevo entre en uso.
        try copia.guardar(destinos)
        // `ejecutar` deja las carpetas en su sitio; hasta aquí el disco del que salen tiene que seguir siendo el mismo.
        try CambioTroncal.comprobacionDelOrigen(de: copia.plan, detector: detector)()
        var configuracion = ConfiguracionAlmacenamiento.cargar(de: destinos.almacenamiento)
        configuracion.troncal = AsignacionVolumen(uuid: nuevo.uuid, nombre: nuevo.nombre, ruta: nuevo.ruta)
        configuracion = try CambioTroncal.confirmar(
            configuracion: configuracion, nuevo: nuevo, destinos: destinos, detector: detector,
            dispositivoSistema: dispositivoSistema, aceptaDiscoInterno: aceptaDiscoInterno, plan: copia.plan)
        try copia.darPorCopiada(destinos, detector: detector, dispositivoSistema: dispositivoSistema)
        return (copia, configuracion)
    }

    /// La misma copia con el plan de ahora: el origen pudo cambiar desde que se cortó. Lleva todas las carpetas que se
    /// pidieron o ninguna: si falta el disco de alguna, falla con su nombre.
    public func actualizada(nuevo: VolumenMontado, destinos: DestinosConfiguracion,
                            detector: any DetectorVolumenes, dispositivoSistema: dev_t? = nil) throws -> CopiaPendiente {
        try CambioTroncal.comprobacionDelOrigen(de: plan, detector: detector)()
        guard let datos = plan.pares.first?.origen else { return self }
        var copia = self
        copia.plan = try CambioTroncal.planificar(datosBrida: datos, troncalActual: troncalPrevio, nuevo: nuevo,
                                                  detector: detector, destinos: destinos,
                                                  dispositivoSistema: dispositivoSistema)
        if let falta = plan.pares.first(where: { par in !copia.plan.pares.contains { $0.origen == par.origen } }) {
            throw MigracionAlmacenamiento.Error.origenNoLegible(falta.origen.path)
        }
        return copia
    }

    /// Termina lo que sigue al cambio de disco, también si se cortó justo después de confirmarlo. Lo que se escribió en
    /// el disco anterior mientras tanto se lleva al nuevo; si falta alguno de los dos, se hará cuando estén.
    public mutating func darPorCopiada(_ destinos: DestinosConfiguracion, detector: any DetectorVolumenes,
                                       dispositivoSistema: dev_t? = nil) throws {
        if let alDia = try? CambioTroncal.llevarLoPosterior(plan, detector: detector, dispositivoSistema: dispositivoSistema) {
            plan = alDia
        }
        CambioTroncal.rematar(plan, configuracion: .cargar(de: destinos.almacenamiento), carpetaPersonal: destinos.carpetaPersonal)
        fase = .copiada
        try guardar(destinos)
    }

    /// Los enlaces, dentro y fuera de la copia, que aún llevan al origen. Con alguno no se ofrece borrarlo.
    public func enlacesAlOrigen(_ destinos: DestinosConfiguracion) -> [String] {
        let anteriores = ConfiguracionAlmacenamiento.cargar(de: destinos.almacenamiento).adicionales.flatMap(\.bibliotecas)
        return CambioTroncal.enlacesAlOrigen(plan) + CatalogosMudados.enlacesPendientes(
            plan.mudanzas, bibliotecas: anteriores.map { URL(fileURLWithPath: $0.raiz, isDirectory: true) },
            carpetaPersonal: destinos.carpetaPersonal)
    }

    /// Borra lo que se copió del disco anterior y, si no queda nada que comprobar, olvida la nota.
    public func borrarOrigen(_ destinos: DestinosConfiguracion, detector: any DetectorVolumenes,
                             dispositivoSistema: dev_t? = nil, baseActiva: URL? = nil) throws -> ResultadoBorrado {
        let pendientes = enlacesAlOrigen(destinos)
        guard pendientes.isEmpty else { throw CambioTroncal.Error.enlacesAlOrigen(pendientes) }
        let resultado = try CambioTroncal.borrarOrigenes(plan, detector: detector, dispositivoSistema: dispositivoSistema,
                                                         baseActiva: baseActiva, enUso: true)
        Self.olvidar(destinos)
        return resultado
    }

    /// Recuerda que hay que retirar lo copiado cuando vuelva el disco.
    public func cancelar(_ destinos: DestinosConfiguracion) throws {
        var copia = self
        copia.fase = .cancelada
        try copia.guardar(destinos)
    }

    /// Deja de copiar: lo que ya estaba en el disco nuevo se borra (los originales siguen en su sitio). Hacen falta los dos
    /// discos: sin el de origen no se sabe si lo copiado es lo único que queda. Lo que no se pueda retirar ahora se
    /// recuerda y se retira cuando estén.
    public func descartar(_ destinos: DestinosConfiguracion, detector: any DetectorVolumenes) {
        let montados = detector.montados()
        let hayDestino = destino(entre: montados) != nil
        let retirables = plan.pares.filter { hayDestino && (try? CambioTroncal.exigirOrigen($0, montados: montados)) != nil }
        for par in retirables {
            CambioTroncal.descartarCopia(de: par)
            // La carpeta que se creó para alojarla, si queda vacía.
            let contenedora = par.destino.deletingLastPathComponent().path
            if contenedora != plan.volumenRuta { rmdir(contenedora) }
        }
        if fase != .copiada, retirables.count < plan.pares.count, (try? cancelar(destinos)) != nil { return }
        Self.olvidar(destinos)
    }
}

extension DestinosConfiguracion {
    /// La nota de un cambio de disco sin terminar. Vive con la configuración: nunca en una carpeta que se mueve.
    var copia: URL { diario.deletingLastPathComponent().appendingPathComponent("almacenamiento-copia.json") }
}
