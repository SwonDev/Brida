//
//  AlmacenAceleracionAppleSilicon.swift — estado del interruptor «Aceleración Apple Silicon»
//
//  Dos pasos: preparar describe lo que se hará (versión, licencia, red y respaldo)
//  y confirmar ejecuta con la huella exacta que se mostró. Nunca se instala por
//  abrir la pantalla ni por un cambio de estado leído.
//

import GestorModelosCore
import Observation

enum FaseAceleracionAppleSilicon: Sendable, Equatable {
    case inicial, cargando, listo, error(String)
}

enum AccionEnCursoAceleracion: Sendable, Equatable {
    case preparando
    case instalando
    case retirando
}

@Observable
@MainActor
final class AlmacenAceleracionAppleSilicon {
    private let cliente: any ClienteAceleracionAppleSilicon
    private(set) var fase: FaseAceleracionAppleSilicon = .inicial
    private(set) var estado: AceleracionAppleSilicon?
    private(set) var preparacion: PreparacionAceleracionAppleSilicon?
    private(set) var accion: AccionEnCursoAceleracion?
    private(set) var aviso: String?
    private(set) var avisoEsError = false

    init(cliente: any ClienteAceleracionAppleSilicon = BackendCliente()) {
        self.cliente = cliente
    }

    var ocupada: Bool { accion != nil }
    var estaActiva: Bool { estado?.estaActiva == true }
    var puedeAlternar: Bool {
        guard let estado, !ocupada else { return false }
        return estado.instalada ? estado.puedeDesactivar : estado.puedeActivar
    }

    /// Título del interruptor: la sección ya se llama «Aceleración Apple Silicon»; aquí va la acción.
    var etiquetaInterruptor: String {
        estaActiva ? TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.001") : TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.002")
    }

    /// Texto de estado solo mientras se trabaja: el estado estable ya lo dice la insignia.
    var textoProgreso: String? {
        guard let accion else { return nil }
        switch accion {
        case .preparando: return TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.003")
        case .instalando: return TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.004")
        case .retirando: return TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.005")
        }
    }

    var textoEstado: String {
        if let accion {
            switch accion {
            case .preparando: return TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.003")
            case .instalando: return TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.004")
            case .retirando: return TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.005")
            }
        }
        guard let estado else {
            return fase == .cargando ? TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.006") : TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.007")
        }
        return estado.estado.titulo
    }

    /// Texto corto para la fila, sin repetir el título de la sección.
    var textoResumen: String? {
        guard let estado else { return nil }
        var partes = [estado.textoVersion]
        if !estado.esCompatible { partes.append(estado.soporte.titulo) }
        return partes.joined(separator: " · ")
    }

    func cargar() async {
        guard accion == nil else { return }
        if estado == nil { fase = .cargando }
        do {
            let respuesta = try await cliente.estadoAceleracionAppleSilicon()
            if let mensaje = Self.mensaje(respuesta.error) {
                if estado == nil { fase = .error(mensaje) }
                avisoEsError = true
                aviso = mensaje
                return
            }
            estado = respuesta.aceleracion
            fase = .listo
            if avisoEsError { aviso = nil; avisoEsError = false }
        } catch {
            let texto = Self.texto(error)
            if estado == nil {
                fase = .error(texto)
            } else {
                // Ya había un estado: se conserva a la vista y el fallo de la relectura se dice.
                avisoEsError = true
                aviso = texto
            }
        }
    }

    func releer() async { await cargar() }

    /// Primer paso del interruptor: prepara la acción contraria al estado actual.
    func alternar() async {
        guard let estado, !ocupada else { return }
        accion = .preparando
        defer { accion = nil }
        do {
            let respuesta = try await cliente.prepararAceleracionAppleSilicon(
                estado.instalada ? .desactivar : .activar, sinRed: false)
            if let mensaje = Self.mensaje(respuesta.error) {
                preparacion = nil
                avisoEsError = true
                aviso = mensaje
            } else {
                preparacion = respuesta.preparacion
                avisoEsError = false
                aviso = nil
            }
        } catch {
            preparacion = nil
            avisoEsError = true
            aviso = Self.texto(error)
        }
    }

    func cancelar() { preparacion = nil }

    /// Segundo paso: solo la huella preparada. El backend rechaza cualquier otra.
    func confirmar() async {
        guard let preparacion, !ocupada else { return }
        accion = preparacion.esActivacion ? .instalando : .retirando
        defer { accion = nil }
        do {
            let respuesta = try await cliente.aplicarAceleracionAppleSilicon(
                EntradaAceleracionAppleSilicon(accion: preparacion.accion, huella: preparacion.huella))
            if let mensaje = Self.mensaje(respuesta.error) {
                avisoEsError = true
                aviso = mensaje
            } else {
                avisoEsError = false
                aviso = respuesta.resultado?.mensaje
                    ?? (preparacion.esActivacion ? TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.008") : TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.009"))
                self.preparacion = nil
            }
            if let nueva = respuesta.aceleracion {
                estado = nueva
                fase = .listo
            } else {
                await cargar()
            }
        } catch {
            avisoEsError = true
            aviso = Self.texto(error)
        }
    }

    static func mensaje(_ error: ErrorContrato) -> String? {
        if case let .fallo(_, mensaje) = error { return ErrorLegible.legible(mensaje) }
        return nil
    }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje), let .datosNoValidos(mensaje):
                return ErrorLegible.legible(mensaje)
            case .confirmacionInvalida:
                return TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.010")
            }
        }
        return TextosZona02a.t("zona02a.almacenaceleracionapplesiliconsw.011")
    }
}
