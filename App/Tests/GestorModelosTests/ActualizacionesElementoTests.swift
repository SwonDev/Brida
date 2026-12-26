//
//  ActualizacionesElementoTests.swift — contrato y flujo por elemento
//
//  Prueba lo que la persona ve y provoca: el inventario tipado, la preparación
//  con su impacto, la confirmación que conserva el plan exacto, la firma solo
//  cuando el backend la exige, el progreso/cancelación y el desenlace con
//  vuelta atrás. El ejecutor es un doble: aquí no se toca ningún motor.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

// MARK: - Dobles

private actor EjecutorActualizacionesDoble: EjecutorBackend {
    private var respuestas: [String: Data]
    private let retardoAplicar: Duration
    private(set) var vistas: [[String]] = []
    private(set) var cuerpos: [(argv: String, datos: Data)] = []

    init(respuestas: [String: Data], retardoAplicar: Duration = .zero) {
        self.respuestas = respuestas
        self.retardoAplicar = retardoAplicar
    }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        vistas.append(orden.argumentos)
        let clave = orden.argumentos.joined(separator: " ")
        if let datos = jsonStdin { cuerpos.append((clave, datos)) }
        if clave == "actualizaciones-elemento aplicar --json-stdin", retardoAplicar > .zero {
            try await Task.sleep(for: retardoAplicar)
        }
        guard let datos = respuestas[clave] ?? respuestas[orden.argumentos[0]] else {
            throw ErrorBackend.fallo(codigo: "doble", mensaje: "respuesta no preparada: \(clave)")
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    func vistos() -> [[String]] { vistas }

    func cuerpo(_ argv: String) -> Data? {
        cuerpos.last(where: { $0.argv == argv })?.datos
    }
}

private final class FirmadorActualizacionesDoble: FirmadorConfirmacionesBrida, @unchecked Sendable {
    private(set) var llamadas: [(accion: String, huella: String)] = []

    func claveLocal() async throws -> ClavePublicaFirmaBrida? { nil }
    func asegurarClave() async throws -> ClavePublicaFirmaBrida { throw ErrorFirmaBrida.claveNoDisponible }
    func crearClavePendiente() async throws -> ClavePublicaFirmaBrida { throw ErrorFirmaBrida.claveNoDisponible }
    func activarClavePendiente() async throws {}
    func activarClavePendiente(si huella: String) async throws -> Bool { true }
    func actualizarAccionesPermitidas(_ acciones: Set<String>) async {}

    func firmar(accion: String, huella: String, confirmacion: ConfirmacionHumana?) async throws
        -> DatosFirmaBrida
    {
        llamadas.append((accion, huella))
        return DatosFirmaBrida(fecha: "2026-11-30T10:00:00Z", nonce: "n-1", valor: "ZmlybWE=")
    }

    func firmarRotacion(clavePublicaNueva: String, huellaClaveActual: String,
                        confirmacion: ConfirmacionHumana?) async throws -> DatosFirmaBrida
    {
        try await firmar(accion: "rotacion", huella: huellaClaveActual, confirmacion: confirmacion)
    }
}

// MARK: - Datos del contrato

private enum JSONR4 {
    static func datos(_ texto: String) -> Data { Data(texto.utf8) }

    static let elementoNodo = """
    {"id":"nodo:Demo","categoria":"nodo","nombre":"Demo","seccion":"Motores · ComfyUI · Nodos",
     "gestion":"nodos.py","habilitado":true,"instalada":"v1.0.0","disponible":"v1.1.0",
     "canal":"beta","fijada":null,"automatico":true,"estado":"actualizacion","detalle":null,
     "comprobado":1764500400.0,
     "acciones":[{"id":"comprobar","habilitada":true,"motivo":null},
                 {"id":"actualizar","habilitada":true,"motivo":null},
                 {"id":"canal","habilitada":true,"motivo":null},
                 {"id":"revertir","habilitada":false,"motivo":"no hay snapshots de este nodo"},
                 {"id":"historial","habilitada":true,"motivo":null}],
     "riesgo":{"pesos":false,"reinicio":true,"en_uso":null},
     "autorizacion":{"estado":"autorizada","motivo":"","fecha_alta":"2026-11-30T08:00:00Z"}}
    """

    static let elementos = """
    {"version_contrato":1,"estado":"ok","generado":"2026-11-30T10:00:00Z",
     "elementos":[\(elementoNodo)],"error":null}
    """

    static let preparado = """
    {"version_contrato":1,"elemento":"nodo:Demo","categoria":"nodo","accion":"actualizar",
     "estado":"preparado",
     "impacto":{"tipo":"nodo","de":"v1.0.0","a":"v1.1.0","bytes":50331648,"pesos":false,
                "reinicio":true,"conserva":"snapshot del conjunto de nodos antes de cambiar",
                "requisitos":{"anadidos":["torch"],"quitados":[],"instalados":false},
                "comfyui_activo":null},
     "snapshot":{"se_creara":true,"contenido":"estado de todos los nodos: commit, remoto y encendido"},
     "plan":{"id":"Demo","destino":"a1b2c3"},
     "confirmacion":{"requerida":true,"huella":"huella-nodo","confirmado":false},
     "efectos":["se guarda un snapshot del conjunto de nodos antes de tocar"],
     "detalle":null,"error":null}
    """

    static let aplicadoRevertido = """
    {"version_contrato":1,"elemento":"nodo:Demo","estado":"fallido","revertido":true,
     "simulado":false,"efectos":["la prueba de humo falló y se restauró el commit anterior"],
     "error":{"codigo":"humo","mensaje":"La prueba de humo falló. Se restauró la versión anterior automáticamente."},
     "snapshot":{"se_creara":true,"id":"20261130T100000Z-a1b2c3d4"}}
    """

    static let progreso = """
    {"version_contrato":1,"estado":"ok","elemento":"nodo:Demo","accion":"actualizar",
     "fase":"ejecutando","detalle":"aplicando el cambio y su prueba de humo",
     "desde":"2026-11-30T10:00:00Z","actualizado":"2026-11-30T10:00:01Z",
     "cancelacion_solicitada":false,"error":null}
    """

    static let historial = """
    {"version_contrato":1,"estado":"ok","elemento":"nodo:Demo",
     "snapshots":[{"id":"20261130T100000Z-a1b2c3d4","creado":"2026-11-30T10:00:00Z",
                   "motivo":"actualizar Demo","huella":"abc","nodos":4}],"error":null}
    """

    static let firmaObligatoria = """
    {"version_contrato":1,"registrada":true,"huella_clave":"sha256:abc","registrada_el":"2026-11-25",
     "modo":"obligatoria","algoritmo":"ecdsa-p256-sha256",
     "max_desfase_s":600,"acciones":{},"error":null}
    """
}

// MARK: - Contrato

@Suite("Actualizaciones por elemento", .estadoDePruebaPropio)
@MainActor
struct ActualizacionesElementoTests {
    @Test("el inventario publica versión instalada, disponible, canal y autorización")
    func inventarioTipado() throws {
        let respuesta = try JSONDecoder().decode(RespuestaElementosActualizables.self,
                                                 from: JSONR4.datos(JSONR4.elementos))
        let elemento = try #require(respuesta.elementos.first)
        #expect(elemento.id == "nodo:Demo")
        #expect(elemento.categoria == .nodo)
        #expect(elemento.versionInstalada == "v1.0.0")
        #expect(elemento.versionDisponible == "v1.1.0")
        #expect(elemento.canalVisible == .beta)
        #expect(elemento.automatico)
        #expect(elemento.estado == "actualizacion")
        #expect(elemento.permiteActualizar)
        #expect(!elemento.permiteRevertir)
        #expect(elemento.accion("revertir")?.motivo == "no hay snapshots de este nodo")
        #expect(elemento.comprobado?.texto == "1764500400", "el backend publica ts como número tras comprobar")
        #expect(elemento.autorizacion?.estado == "autorizada")
        #expect(elemento.riesgo?.reinicio == true)
    }

    @Test("el canal fijado enseña su versión y los campos desconocidos no rompen la lectura")
    func toleranciaDelContrato() throws {
        let json = """
        {"version_contrato":1,"estado":"ok","elementos":[
          {"id":"motor:comfyui","categoria":"motor","nombre":"ComfyUI","instalada":123,
           "disponible":"v2","canal":"fijado","fijada":"v1","automatico":false,
           "estado":"fijado","requisitos":null,
           "acciones":[{"id":"actualizar","habilitada":false,"motivo":"fijado"}],
           "riesgo":{"pesos":false,"reinicio":true,"en_uso":true}}],"error":null}
        """
        let respuesta = try JSONDecoder().decode(RespuestaElementosActualizables.self,
                                                 from: JSONR4.datos(json))
        let elemento = try #require(respuesta.elementos.first)
        #expect(elemento.versionInstalada == "123")
        #expect(elemento.esFijado)
        #expect(elemento.versionFijada == "v1")
        #expect(elemento.riesgo?.enUso == nil)
        #expect(!elemento.permiteActualizar)
    }

    @Test("el catálogo de motores completa la versión y el estado del bloque cuando falta en su inventario")
    func versionDetectadaCompletaEstadoActualizacion() {
        #expect(PresentacionActualizacionElemento.versionDisponible(contrato: nil,
                                                                      detectada: "v0.47.0") == "v0.47.0")
        #expect(PresentacionActualizacionElemento.estadoVisible(contrato: "sin_datos",
                                                                  versionDetectada: "v0.47.0")
                == "Actualización disponible")
        #expect(PresentacionActualizacionElemento.estadoVisible(contrato: "al_dia",
                                                                  versionDetectada: nil) == "Al día")
    }

    @Test("la falta de autorización automática conserva la actualización manual y explica la acción")
    func actualizacionManualSinAutorizacionAutomatica() throws {
        let accion = try JSONDecoder().decode(AccionElementoActualizable.self,
            from: JSONR4.datos("{\"id\":\"actualizar\",\"habilitada\":false,\"motivo\":\"Sin autorización automática\"}"))
        let decision = PresentacionActualizacionElemento.accionManual(accion: accion,
                                                                        versionDetectada: "v0.47.0",
                                                                        automaticoAutorizado: false,
                                                                        fijado: false)
        #expect(decision.habilitada)
        #expect(decision.motivo?.localizedCaseInsensitiveContains("manual") == true)
        let fijada = PresentacionActualizacionElemento.accionManual(accion: accion,
                                                                      versionDetectada: "v0.47.0",
                                                                      automaticoAutorizado: false,
                                                                      fijado: true)
        #expect(!fijada.habilitada)
        #expect(fijada.motivo?.contains("Canal de actualización") == true)
        #expect(!PresentacionActualizacionElemento.accionManual(accion: accion,
                                                                 versionDetectada: "v0.47.0",
                                                                 automaticoAutorizado: true,
                                                                 fijado: false).habilitada)
    }

    @Test("la automática sin autorización ofrece activación con Brida")
    func activacionAutomaticaAccionable() {
        #expect(PresentacionActualizacionElemento.tituloAccionAutomatica(autorizada: false)
                == "Activar con Brida…")
        #expect(PresentacionActualizacionElemento.ayudaAccionAutomatica(autorizada: false)
                .localizedCaseInsensitiveContains("autorización"))
    }

    @Test("activar la automática abre la confirmación de Brida y envía la política elegida")
    func flujoActivarAutomatico() async throws {
        let respuestaCanal = """
        {"version_contrato":1,"elemento":"motor:comfyui","estado":"preparado",
         "canal":"estable","automatico":true,
         "confirmacion":{"requerida":true,"huella":"huella-automatica","confirmado":false},
         "efectos":[],"error":null}
        """
        let ejecutor = EjecutorActualizacionesDoble(respuestas: [
            "actualizaciones-elemento canal --json-stdin": JSONR4.datos(respuestaCanal)
        ])
        let almacen = AlmacenActualizacionesElemento(cliente: BackendCliente(ejecutor: ejecutor),
                                                     firmador: FirmadorActualizacionesDoble(),
                                                     simulacion: false)
        let elemento = try JSONDecoder().decode(ElementoActualizable.self, from: JSONR4.datos("""
        {"id":"motor:comfyui","categoria":"motor","nombre":"ComfyUI",
         "automatico":false,"estado":"sin_datos","canal":"estable","acciones":[],
         "autorizacion":{"estado":"sin_autorizacion","motivo":"","fecha_alta":null}}
        """))

        #expect(await almacen.prepararAutomatico(elemento))
        #expect(almacen.fasePolitica == .esperandoConfirmacion)
        #expect(almacen.confirmacionPolitica?.confirmacion?.huella == "huella-automatica")
        let crudo = try #require(await ejecutor.cuerpo("actualizaciones-elemento canal --json-stdin"))
        let cuerpo = try #require(try JSONSerialization.jsonObject(with: crudo) as? [String: Any])
        #expect(cuerpo["version_contrato"] as? Int == 1)
        #expect(cuerpo["automatico"] as? Bool == true)
    }

    @Test("la confirmación conserva el plan exacto y añade huella y firma sin perder campos")
    func cuerpoConfirmado() throws {
        let cruda = JSONR4.datos(JSONR4.preparado)
        let firma = DatosFirmaBrida(fecha: "2026-11-30T10:00:00Z", nonce: "n", valor: "dg==")
        let cuerpo = try #require(AlmacenActualizacionesElemento.cuerpoConfirmado(
            cruda, huella: "huella-nodo", firma: firma))
        let objeto = try #require(try JSONSerialization.jsonObject(with: cuerpo) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect((objeto["plan"] as? [String: Any])?["destino"] as? String == "a1b2c3")
        let confirmacion = try #require(objeto["confirmacion"] as? [String: Any])
        #expect(confirmacion["confirmado"] as? Bool == true)
        #expect(confirmacion["huella"] as? String == "huella-nodo")
        #expect((confirmacion["firma"] as? [String: Any])?["valor"] as? String == "dg==")
        #expect(AlmacenActualizacionesElemento.cuerpoConfirmado(Data("no json".utf8),
                                                                huella: "x", firma: nil) == nil)
    }

    @Test("el historial del contrato se decodifica")
    func historialDecodifica() throws {
        _ = try JSONDecoder().decode(RespuestaHistorialElemento.self,
                                     from: JSONR4.datos(JSONR4.historial))
    }

    @Test("cada elemento firma con la acción que declara el backend")
    func accionesDeFirma() {
        #expect(AlmacenActualizacionesElemento.accionFirma(categoria: "motor", accion: .actualizar)
                == "motor.instalar")
        #expect(AlmacenActualizacionesElemento.accionFirma(categoria: "motor", accion: .revertir)
                == "motor.revertir")
        #expect(AlmacenActualizacionesElemento.accionFirma(categoria: "modelo", accion: .actualizar)
                == "actualizar_modelo.ejecutar")
        #expect(AlmacenActualizacionesElemento.accionFirma(categoria: "modelo", accion: .revertir)
                == "actualizar_modelo.revertir")
        #expect(AlmacenActualizacionesElemento.accionFirma(categoria: "runtime", accion: .actualizar)
                == "actualizaciones.runtime")
        #expect(AlmacenActualizacionesElemento.accionFirma(categoria: "nodo", accion: .desactivar)
                == "actualizaciones.nodo")
        #expect(AlmacenActualizacionesElemento.accionFirma(categoria: "nodo", accion: .revertir)
                == "actualizaciones.revertir")
        #expect(AlmacenActualizacionesElemento.accionFirma(categoria: "runtime", accion: .revertir)
                == "actualizaciones.revertir")
        #expect(AccionFirmableBrida.actualizacionesPolitica.rawValue == "actualizaciones.politica")
        #expect(AccionFirmableBrida.nombresContrato.contains("actualizaciones.nodo"))
    }

    @Test("las entradas por stdin llevan version_contrato y solo lo elegido")
    func entradaJSON() throws {
        let entrada = EntradaActualizacionesElemento(
            elemento: "nodo:Demo", canal: "estable", automatico: true,
            confirmacion: .init(confirmado: true, huella: "h",
                                firma: DatosFirmaBrida(fecha: "f", nonce: "n", valor: "v")))
        let objeto = try #require(try JSONSerialization.jsonObject(with: entrada.datosJSON()) as? [String: Any])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["elemento"] as? String == "nodo:Demo")
        #expect(objeto["automatico"] as? Bool == true)
        #expect((objeto["confirmacion"] as? [String: Any])?["huella"] as? String == "h")
        #expect(objeto["categoria"] == nil)
        #expect(objeto["accion"] == nil)
    }

    // MARK: Flujo del almacén

    private func ejecutor(aplicar: String = JSONR4.aplicadoRevertido) -> EjecutorActualizacionesDoble {
        EjecutorActualizacionesDoble(respuestas: [
            "firma estado --json": JSONR4.datos(JSONR4.firmaObligatoria),
            "actualizaciones-elemento elementos --json": JSONR4.datos(JSONR4.elementos),
            "actualizaciones-elemento preparar --json-stdin": JSONR4.datos(JSONR4.preparado),
            "actualizaciones-elemento aplicar --json-stdin": JSONR4.datos(aplicar),
            "actualizaciones-elemento progreso --json-stdin": JSONR4.datos(JSONR4.progreso),
            "actualizaciones-elemento historial --json-stdin": JSONR4.datos(JSONR4.historial),
        ])
    }

    private func elementoDePrueba(_ ejecutor: EjecutorActualizacionesDoble) async throws
        -> (AlmacenActualizacionesElemento, ElementoActualizable)
    {
        let almacen = AlmacenActualizacionesElemento(cliente: BackendCliente(ejecutor: ejecutor),
                                                     firmador: FirmadorActualizacionesDoble(),
                                                     simulacion: false)
        await almacen.cargar(.nodo)
        let elemento = try #require(almacen.elementos(de: .nodo).first)
        return (almacen, elemento)
    }

    @Test("preparar y confirmar aplica con la firma y deja la vuelta atrás visible")
    func flujoCompleto() async throws {
        let ejecutor = ejecutor()
        let (almacen, elemento) = try await elementoDePrueba(ejecutor)
        let preparado = await almacen.preparar(elemento)
        #expect(preparado)
        #expect(almacen.fasePreparacion == .preparada)
        #expect(almacen.preparacion?.impacto?.bytes == 50_331_648)
        #expect(almacen.preparacion?.snapshot?.seCreara == true)

        await almacen.confirmar(confirmacion: ConfirmacionHumana.trasClicExplicito(
            accion: "actualizaciones.nodo", huella: "huella-nodo"))
        #expect(almacen.faseAplicacion == .terminada)
        #expect(almacen.resultado?.revertido == true)
        #expect(almacen.resultado?.estado == "fallido")
        #expect(almacen.errorAplicacion?.contains("Se restauró") == true)
        let crudo = try #require(await ejecutor.cuerpo("actualizaciones-elemento aplicar --json-stdin"))
        let cuerpo = try #require(try JSONSerialization.jsonObject(with: crudo) as? [String: Any])
        #expect(cuerpo["plan"] != nil)
        let confirmacion = cuerpo["confirmacion"] as? [String: Any]
        #expect(confirmacion?["confirmado"] as? Bool == true)
        #expect(confirmacion?["firma"] is [String: Any])
        #expect(almacen.errorHistorial == nil, "\(almacen.errorHistorial ?? "")")
        #expect(almacen.historial("nodo:Demo")?.count == 1)
    }

    @Test("con clave registrada firma la acción del elemento y la envía")
    func flujoConFirma() async throws {
        let ejecutor = ejecutor()
        let firmador = FirmadorActualizacionesDoble()
        let almacen = AlmacenActualizacionesElemento(cliente: BackendCliente(ejecutor: ejecutor),
                                                     firmador: firmador, simulacion: false)
        await almacen.cargar(.nodo)
        let elemento = try #require(almacen.elementos(de: .nodo).first)
        #expect(await almacen.preparar(elemento))
        await almacen.confirmar(confirmacion: ConfirmacionHumana.trasClicExplicito(
            accion: "actualizaciones.nodo", huella: "huella-nodo"))
        #expect(firmador.llamadas.map(\.accion) == ["actualizaciones.nodo"])
        #expect(firmador.llamadas.map(\.huella) == ["huella-nodo"])
        let crudo = try #require(await ejecutor.cuerpo("actualizaciones-elemento aplicar --json-stdin"))
        let cuerpo = try #require(try JSONSerialization.jsonObject(with: crudo) as? [String: Any])
        let firma = (cuerpo["confirmacion"] as? [String: Any])?["firma"] as? [String: Any]
        #expect(firma?["valor"] as? String == "ZmlybWE=")
    }

    @Test("la simulación no firma aunque el backend esté en obligatorio")
    func simulacionNoFirma() async throws {
        let ejecutor = ejecutor()
        let firmador = FirmadorActualizacionesDoble()
        let almacen = AlmacenActualizacionesElemento(cliente: BackendCliente(ejecutor: ejecutor),
                                                     firmador: firmador, simulacion: true)
        await almacen.cargar(.nodo)
        let elemento = try #require(almacen.elementos(de: .nodo).first)
        #expect(await almacen.preparar(elemento))
        await almacen.confirmar(confirmacion: nil)
        #expect(firmador.llamadas.isEmpty)
        #expect(almacen.faseAplicacion == .terminada)
    }

    @Test("cancelar pide la cancelación de la operación viva y la envía al backend")
    func cancelacion() async throws {
        let ejecutor = EjecutorActualizacionesDoble(respuestas: [
            "actualizaciones-elemento elementos --json": JSONR4.datos(JSONR4.elementos),
            "actualizaciones-elemento preparar --json-stdin": JSONR4.datos(JSONR4.preparado),
            "actualizaciones-elemento aplicar --json-stdin": JSONR4.datos(JSONR4.aplicadoRevertido),
            "actualizaciones-elemento progreso --json-stdin": JSONR4.datos(JSONR4.progreso),
            "actualizaciones-elemento historial --json-stdin": JSONR4.datos(JSONR4.historial),
            "actualizaciones-elemento cancelar --json-stdin": JSONR4.datos("""
            {"version_contrato":1,"estado":"solicitado","elemento":"nodo:Demo",
             "solicitado":"2026-11-30T10:00:01Z","error":null}
            """),
            "firma estado --json": JSONR4.datos(JSONR4.firmaObligatoria),
        ], retardoAplicar: .milliseconds(250))
        let almacen = AlmacenActualizacionesElemento(cliente: BackendCliente(ejecutor: ejecutor),
                                                     firmador: FirmadorActualizacionesDoble(),
                                                     simulacion: false)
        await almacen.cargar(.nodo)
        let elemento = try #require(almacen.elementos(de: .nodo).first)
        #expect(await almacen.preparar(elemento))
        let aplicar = Task {
            await almacen.confirmar(confirmacion: ConfirmacionHumana.trasClicExplicito(
                accion: "actualizaciones.nodo", huella: "huella-nodo"))
        }
        // Techo amplio: el doble tarda 250 ms y la máquina puede estar cargada.
        // La espera termina en cuanto la operación queda viva, no por plazo.
        _ = await esperarConPlazo(cada: .milliseconds(10)) { almacen.aplicandoElemento != nil }
        #expect(almacen.aplicandoElemento == "nodo:Demo")
        await almacen.cancelarOperacion()
        await aplicar.value
        #expect(almacen.cancelacionPedida)
        let vistas = await ejecutor.vistos()
        #expect(vistas.contains { $0.joined(separator: " ") == "actualizaciones-elemento cancelar --json-stdin" })
        #expect(almacen.faseAplicacion == .terminada)
    }
}

// MARK: - Línea de estado del progreso

@Suite("Textos del progreso", .estadoDePruebaPropio)
struct ProgresoTextoTests {
    @Test("cada fase se nombra en lenguaje de usuario")
    func fases() throws {
        let fases: [(String, String)] = [
            ("instantanea", "Guardando una copia por si hay que volver atrás"),
            ("ejecutando", "Aplicando el cambio"),
            ("verificando", "Comprobando que responde"),
            ("revertido", "Revertido"),
            ("cancelado", "Cancelado"),
        ]
        for (fase, esperado) in fases {
            let json = """
            {"version_contrato":1,"estado":"ok","elemento":"nodo:Demo","accion":"actualizar",
             "fase":"\(fase)","cancelacion_solicitada":false,"error":null}
            """
            let progreso = try JSONDecoder().decode(RespuestaProgresoElemento.self,
                                                    from: Data(json.utf8))
            #expect(progreso.faseVisible == esperado)
            #expect(progreso.hayProgreso)
        }
        let sin = try JSONDecoder().decode(
            RespuestaProgresoElemento.self,
            from: Data(#"{"version_contrato":1,"estado":"sin_progreso","elemento":null,"error":null}"#.utf8))
        #expect(!sin.hayProgreso)
        #expect(sin.faseVisible == "Sin operación")
    }
}
