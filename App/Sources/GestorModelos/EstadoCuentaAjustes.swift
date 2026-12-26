//
//  EstadoCuentaAjustes.swift — CRED-AVISO: qué clave usa Brida y de dónde la lee
//
//  Modelo puro de la pantalla Cuentas. No conoce el Llavero ni el archivo: recibe lo que
//  publicó el backend y decide la etiqueta y el aviso. Nunca contiene el valor de la clave.
//
import Foundation
import GestorModelosCore

struct EstadoCuentaAjustes: Equatable, Sendable {
    let proveedor: Proveedor
    let vinculada: Bool
    let origen: OrigenClaveCuenta
    let respaldoActivo: Bool
    let archivoSecretos: String?

    init(proveedor: Proveedor, cuenta: CuentaVinculada?) {
        self.proveedor = proveedor
        self.vinculada = cuenta?.vinculada == true
        self.origen = cuenta?.origenClave ?? .sinClave
        self.respaldoActivo = cuenta?.usaArchivoSecretos == true
        self.archivoSecretos = cuenta?.archivoSecretos
    }

    init(proveedor: Proveedor, respuesta: RespuestaCuenta) {
        self.proveedor = proveedor
        self.vinculada = respuesta.vinculada
        self.origen = respuesta.origenClave
        self.respaldoActivo = respuesta.usaArchivoSecretos
        self.archivoSecretos = respuesta.archivoSecretos
    }

    /// Etiqueta del estado: «Llavero», «Archivo de secretos» o «Sin clave».
    var etiquetaOrigen: String { origen.etiqueta }

    var puedeMostrarArchivo: Bool {
        respaldoActivo && !(archivoSecretos ?? "").isEmpty
    }

    /// Aviso persistente mientras el archivo de secretos siga entregando una clave.
    var avisoRespaldo: String? {
        guard respaldoActivo else { return nil }
        return TextosZona02a.t("cuenta.aviso-respaldo", proveedor.etiqueta)
    }

    /// Mensaje tras desvincular: si queda respaldo, lo dice sin rodeos.
    var mensajeDesvinculacion: String {
        guard respaldoActivo else { return TextosZona02a.t("cuenta.desvinculada", proveedor.etiqueta) }
        return TextosZona02a.t("cuenta.mensaje-desvinculacion")
    }

    var textoAlmacenamiento: String {
        switch origen {
        case .llavero: return TextosZona02a.t("zona02a.estadocuentaajustesswift.001")
        case .archivo: return TextosZona02a.t("zona02a.estadocuentaajustesswift.002")
        case .sinClave: return TextosZona02a.t("zona02a.estadocuentaajustesswift.003")
        }
    }
}
