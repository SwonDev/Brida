//
//  EstadoCuentaAjustesTests.swift — CRED-AVISO: Llavero, archivo de secretos y sin clave
//
//  El modelo no recibe la clave: solo el origen y la ruta del archivo. Estas pruebas fijan
//  las tres etiquetas y que el aviso de desvinculación nombra el respaldo sin mostrar su valor.
//
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("CRED-AVISO · origen de la cuenta", .estadoDePruebaPropio)
struct EstadoCuentaAjustesTests {
    private func cuenta(_ json: String) throws -> CuentaVinculada {
        try JSONDecoder().decode(CuentaVinculada.self, from: Data(json.utf8))
    }

    @Test("Una cuenta del Llavero se etiqueta Llavero y no avisa de respaldo")
    func llavero() throws {
        let valor = try cuenta(
            #"{"vinculada":true,"usuario":"u","fecha":"2026-12-08 10:00:00","origen":"llavero","respaldo_activo":false}"#
        )
        let estado = EstadoCuentaAjustes(proveedor: .hf, cuenta: valor)
        #expect(estado.vinculada)
        #expect(estado.origen == .llavero)
        #expect(estado.etiquetaOrigen == "Llavero")
        #expect(estado.avisoRespaldo == nil)
        #expect(estado.mensajeDesvinculacion == "Cuenta de Hugging Face desvinculada.")
    }

    @Test("El archivo de secretos se distingue y ofrece abrirlo")
    func archivo() throws {
        let valor = try cuenta(
            #"{"vinculada":false,"usuario":null,"fecha":null,"origen":"archivo","respaldo_activo":true,"archivo_secretos":"/Users/x/.config/brida/claves.env"}"#
        )
        let estado = EstadoCuentaAjustes(proveedor: .hf, cuenta: valor)
        #expect(!estado.vinculada)
        #expect(estado.origen == .archivo)
        #expect(estado.etiquetaOrigen == "Archivo de secretos")
        #expect(estado.puedeMostrarArchivo)
        #expect(estado.avisoRespaldo?.contains("archivo de secretos") == true)
        #expect(estado.mensajeDesvinculacion.contains("Quitada del Llavero"))
        #expect(estado.mensajeDesvinculacion.contains("quítala de allí"))
        #expect(!estado.mensajeDesvinculacion.contains("hf_"))
    }

    @Test("Sin clave no se inventa respaldo ni se ofrece Finder")
    func sinClave() throws {
        let valor = try cuenta(#"{"vinculada":false,"usuario":null,"fecha":null}"#)
        let estado = EstadoCuentaAjustes(proveedor: .civitai, cuenta: valor)
        #expect(estado.origen == .sinClave)
        #expect(estado.etiquetaOrigen == "Sin clave")
        #expect(estado.avisoRespaldo == nil)
        #expect(!estado.puedeMostrarArchivo)
        #expect(estado.textoAlmacenamiento == "Sin clave guardada")
    }

    @Test("Llavero y archivo a la vez conservan Llavero y avisan del respaldo")
    func ambos() throws {
        let valor = try cuenta(
            #"{"vinculada":true,"usuario":"v","fecha":"2026-12-08 10:00:00","origen":"llavero","respaldo_activo":true,"archivo_secretos":"/tmp/secrets.env"}"#
        )
        let estado = EstadoCuentaAjustes(proveedor: .civitai, cuenta: valor)
        #expect(estado.vinculada)
        #expect(estado.origen == .llavero)
        #expect(estado.respaldoActivo)
        #expect(estado.avisoRespaldo?.contains("Civitai") == true)
    }

    @Test("La respuesta de desvincular con respaldo produce el mensaje exacto")
    func respuestaDesvinculacion() throws {
        let json = #"""
        {"version_contrato":1,"proveedor":"hf","vinculada":false,"usuario":null,"fecha":null,
         "red":null,"origen":"archivo","respaldo_activo":true,
         "archivo_secretos":"/Users/x/.config/brida/claves.env","error":null}
        """#
        let respuesta = try JSONDecoder().decode(RespuestaCuenta.self, from: Data(json.utf8))
        let estado = EstadoCuentaAjustes(proveedor: .hf, respuesta: respuesta)
        #expect(estado.origen == .archivo)
        #expect(estado.mensajeDesvinculacion ==
            "Quitada del Llavero. Brida sigue encontrando una clave en tu archivo de secretos; "
            + "quítala de allí si no quieres que se use.")
    }

    @Test("Sin clave, el backend publica las dos filas y el almacén queda en listo, no vacío")
    @MainActor
    func sinClaveEnLosDosProveedores() async throws {
        // Una fila por proveedor conocido con su origen; el vacío general solo si no hubiera
        // proveedores. La tabla de Cuentas se pinta con las dos filas «Sin clave».
        let json = #"""
        {"hf":{"vinculada":false,"usuario":null,"fecha":null,"origen":"sin_clave"},
         "civitai":{"vinculada":false,"usuario":null,"fecha":null,"origen":"sin_clave"}}
        """#
        let datos = Data(json.utf8)
        let respuesta = try JSONDecoder().decode(RespuestaCuentas.self, from: datos)
        #expect(respuesta.hf != nil && respuesta.civitai != nil)
        let hf = EstadoCuentaAjustes(proveedor: .hf, cuenta: respuesta.hf)
        let civitai = EstadoCuentaAjustes(proveedor: .civitai, cuenta: respuesta.civitai)
        #expect(hf.origen == .sinClave)
        #expect(civitai.origen == .sinClave)
        #expect(hf.etiquetaOrigen == "Sin clave")
        #expect(civitai.etiquetaOrigen == "Sin clave")
        #expect(hf.avisoRespaldo == nil && civitai.avisoRespaldo == nil)
        #expect(!hf.puedeMostrarArchivo && !civitai.puedeMostrarArchivo)

        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorCuentasMapeo(cuentaVincular: datos, cuentas: datos)),
            ahora: { ahoraFixtureGlobal }
        )
        await almacen.cargarCuentas()
        #expect(almacen.cuentas.fase == .listo)
    }
}
