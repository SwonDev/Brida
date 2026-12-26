//
//  AlmacenPerfilesRendimiento.swift — estado de los perfiles Económico, Equilibrado y Máximo
//
//  Lee el informe del backend, aplica un perfil o revierte el último cambio. Mientras una
//  petición está en vuelo no se envía otra, y el informe que muestra es siempre el que confirma el backend.
//

import GestorModelosCore
import Observation

enum FasePerfilesRendimiento: Equatable {
    case cargando
    case listo
    case error(String)
}

@Observable
@MainActor
final class AlmacenPerfilesRendimiento {
    private let cliente: BackendCliente

    private(set) var informe: InformePerfilesRendimiento?
    private(set) var fase: FasePerfilesRendimiento = .cargando
    /// Motivo del último rechazo del backend, visible sin perder el plan que ya había en pantalla.
    private(set) var aviso: String?
    /// Cambio en curso: bloquea los botones de aplicar y revertir hasta que el backend responde.
    private(set) var ocupado = false

    init(cliente: BackendCliente = BackendCliente()) {
        self.cliente = cliente
    }

    func cargar() async {
        if informe == nil { fase = .cargando }
        aviso = nil
        do {
            informe = try await cliente.perfilesRendimiento()
            fase = .listo
        } catch is CancellationError {
            return
        } catch {
            fase = .error(AlmacenDescargas.texto(error))
        }
    }

    /// Vuelve a leer sin tapar el informe que ya se ve. Si falla, sigue a la vista el anterior.
    func releer() async {
        guard informe != nil, !ocupado else { return }
        do {
            let nuevo = try await cliente.perfilesRendimiento()
            if !ocupado { informe = nuevo }
        } catch {
            // Es una relectura de fondo: sigue a la vista el informe anterior.
        }
    }

    /// Aplica un perfil. Devuelve `false` si el backend lo rechaza o si ya hay un cambio en vuelo.
    @discardableResult
    func aplicar(_ perfil: IdPerfilRendimiento) async -> Bool {
        await cambiar(.aplicar(perfil))
    }

    /// Revierte el último cambio al estado exacto anterior.
    @discardableResult
    func revertir() async -> Bool {
        await cambiar(.revertir)
    }

    /// Deshace lo que Brida ajustó sola en un modelo o decide si puede ajustarlo.
    @discardableResult
    func ajustar(_ accion: AccionPerfilRendimiento) async -> Bool {
        await cambiar(accion)
    }

    private func cambiar(_ accion: AccionPerfilRendimiento) async -> Bool {
        guard !ocupado else { return false }
        ocupado = true
        defer { ocupado = false }
        do {
            informe = try await cliente.cambiarPerfilRendimiento(accion)
            fase = .listo
            aviso = nil
            return true
        } catch is CancellationError {
            return false
        } catch {
            // El plan sigue a la vista y el motivo del rechazo se lee encima: nada falla en silencio.
            aviso = AlmacenDescargas.texto(error)
            if informe == nil { fase = .error(aviso ?? TextosZona02a.t("zona02a.almacenperfilesrendimientoswift.001")) }
            return false
        }
    }
}
