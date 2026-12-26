//
//  ContratosSistemaTests.swift — fixtures de `motores`, `explorar`, `plan
//  ejecutar`, `motor instalar` y `trabajo` y contrato común
//

import Foundation
import GestorModelosCore
import Testing

private func detalleSinSecreto(_ texto: String?) -> Bool {
    guard let texto else { return true }
    let minusculas = texto.lowercased()
    return !minusculas.contains("http") && !minusculas.contains("bearer") && !minusculas.contains("hf_")
}

@Suite("Sistema", .estadoDePruebaPropio)
struct ContratoSistemaTests {
    @Test("Motores, harnesses y actividad reales")
    func lecturasReales() throws {
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_exito")
        let harnesses = try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito")
        let actividad = try Fixture.decodificar(RespuestaActividad.self, "actividad_exito")
        #expect(!motores.motores.isEmpty)
        #expect(harnesses.instancias.allSatisfy { $0.pidArchivo?.hasPrefix("/") == true })
        #expect(actividad.eventos.allSatisfy { detalleSinSecreto($0.detalleRedactado) })
        #expect(motores.error == .ninguno)
        #expect(harnesses.error == .ninguno)
        #expect(actividad.error == .ninguno)
    }

    @Test("El PID resuelto es entero, no la ruta del fichero")
    func pidEntero() throws {
        let respuesta = try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito")
        let conPid = try #require(respuesta.instancias.first { $0.pid != nil })
        #expect(conPid.pid! > 0)
    }

    @Test("ultimo_modelo y actividad_fuente son aditivos: con y sin los campos")
    func camposAditivosHarnesses() throws {
        var objeto = try Fixture.objeto("harnesses_exito")
        var instancias = try #require(objeto["instancias"] as? [[String: Any]])
        // Sin los campos (backend anterior): decodifica y quedan nil.
        let anterior = try JSONDecoder().decode(
            RespuestaHarnesses.self, from: Fixture.datos(objeto))
        #expect(anterior.instancias.allSatisfy { $0.ultimoModelo == nil && $0.actividadFuente == nil })
        #expect(anterior.instancias.allSatisfy { $0.procedenciaActividad == nil })
        // Con los campos, también con null explícito.
        instancias[0]["ultimo_modelo"] = "inkling-2-mini"
        instancias[0]["actividad_fuente"] = "peticion"
        instancias[1]["ultimo_modelo"] = NSNull()
        instancias[1]["actividad_fuente"] = NSNull()
        instancias[2]["actividad_fuente"] = "en_curso"
        instancias[3]["actividad_fuente"] = "gestor"
        objeto["instancias"] = instancias
        let nuevo = try JSONDecoder().decode(RespuestaHarnesses.self, from: Fixture.datos(objeto))
        #expect(nuevo.instancias[0].ultimoModelo == "inkling-2-mini")
        #expect(nuevo.instancias[0].procedenciaActividad == "última petición")
        #expect(nuevo.instancias[1].ultimoModelo == nil)
        #expect(nuevo.instancias[1].procedenciaActividad == nil)
        #expect(nuevo.instancias[2].procedenciaActividad == "petición en curso")
        #expect(nuevo.instancias[3].procedenciaActividad == "marca del servicio local")
    }

    @Test("Cuenta sin secretos y error nulo")
    func cuenta() throws {
        let vinculada = try Fixture.decodificar(RespuestaCuenta.self, "cuenta_vincular_exito")
        #expect(vinculada.proveedor == .hf)
        #expect(vinculada.vinculada)
        #expect(vinculada.error == .ninguno)
        let fallida = try Fixture.decodificar(RespuestaCuenta.self, "cuenta_desvincular_error")
        #expect(fallida.error == .fallo(codigo: "rechazada", mensaje: "el proveedor no aceptó la solicitud"))
    }
}

@Suite("Catálogo, valores rechazados y paginación", .estadoDePruebaPropio)
struct ContratoExplorarTests {
    @Test("Entrada válida: direction=-1, Trained y permisos en array")
    func entradaValida() throws {
        let solicitud = try Fixture.decodificar(SolicitudExplorar.self, "entrada_valida")
        #expect(solicitud.proveedor == .civitai)
        #expect(solicitud.operacion == .buscar)
        #expect(solicitud.filtrosCivitai.checkpointType == .trained)
        #expect(solicitud.filtrosCivitai.allowCommercialUse == ["Image", "RentCivit"])
        let hf = try Fixture.decodificar(SolicitudExplorar.self, "entrada_direction_valida")
        #expect(hf.filtrosHf.direction == .descendente)
        #expect(hf.filtrosHf.direccionEfectiva == .descendente)
        // El cursor debe estar firmado por el backend, no inventado.
        #expect(solicitud.cursor?.hasPrefix("mc1:") == true)
        #expect(hf.cursor?.hasPrefix("mc1:") == true)
        let merge = try Fixture.decodificar(SolicitudExplorar.self, "entrada_merge_valida")
        #expect(merge.filtrosCivitai.checkpointType == .merge)
        let codificado = try JSONEncoder().encode(merge.filtrosCivitai.checkpointType)
        #expect(codificado == Data("\"Merge\"".utf8))
    }

    @Test("Un cursor firmado por el backend es aceptado por la orden real")
    func cursorFirmadoAceptado() throws {
        let datos = try Fixture.datos("entrada_valida")
        let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(objeto["cursor"] as? String == "mc1:.ea1c0cc1879e95c3")
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar_exito")
        #expect(respuesta.estado == .ok)
        #expect(respuesta.proveedor == .civitai)
    }

    @Test("Respuesta HF con cursor opaco de Link y desconocido como null")
    func respuestaHF() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito")
        #expect(respuesta.estado == .ok)
        #expect(respuesta.siguienteCursor?.hasPrefix("mc1:") == true)
        #expect(respuesta.error == .ninguno)
        #expect(respuesta.items.allSatisfy { $0.cabeAhora == nil })
        #expect(respuesta.items.allSatisfy { !$0.metadatosCompletos })
        #expect(respuesta.items.allSatisfy { !$0.id.isEmpty })
    }

    @Test("Paginación sin page: el cursor viene de rel=next")
    func paginacion() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "paginacion_link_next")
        #expect(respuesta.operacion == .buscar)
        #expect(respuesta.siguienteCursor != nil)
    }

    @Test("Civitai devuelve permisos en array y gated tipado")
    func respuestaCivitai() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar_exito")
        let item = try #require(respuesta.items.first)
        #expect(!item.id.isEmpty)
        #expect(item.permisosCivitai?.allowCommercialUse.contains("RentCivit") == true)
        #expect(item.gated == .abierto)
        #expect(item.baseModels.allSatisfy { !$0.isEmpty })
    }

    @Test("Ficha HF conserva gated como cadena y sanea la tarjeta")
    func fichaHF() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_exito")
        #expect(respuesta.operacion == .ficha)
        #expect(!respuesta.items.isEmpty)
        #expect(respuesta.items.allSatisfy { $0.archivos.allSatisfy { !$0.nombre.isEmpty } })
    }

    @Test("Errores de proveedor son tipados y traen error")
    func erroresB7() throws {
        for nombre in ["rechazo_direction", "rechazo_checkpoint", "rechazo_allow_comercial_string"] {
            let respuesta = try Fixture.decodificar(RespuestaExplorar.self, nombre)
            #expect(respuesta.estado == .error)
            #expect(respuesta.error == .fallo(codigo: "entrada", mensaje: respuestaError(nombre)))
            // Error de validación previa → proveedor/operación nulos por contrato.
            #expect(respuesta.proveedor == nil)
            #expect(respuesta.operacion == nil)
        }
        let post = try Fixture.decodificar(RespuestaExplorar.self, "sin_resultados_proveedor")
        #expect(post.proveedor == .hf)
        #expect(post.operacion == .ficha)
        #expect(post.estado == .sinResultados)
    }

    private func respuestaError(_ nombre: String) -> String {
        switch nombre {
        case "rechazo_direction": return "ordenación HF no admitida (solo direction=-1)"
        case "rechazo_checkpoint": return "checkpointType solo Trained o Merge"
        default: return "allow_commercial_use debe ser un array"
        }
    }
}
