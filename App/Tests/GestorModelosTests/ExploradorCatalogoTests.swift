//
//  ExploradorCatalogoTests.swift — Civitai y `planificar` del explorador
//
//  Continuación de `ExploradorTests` para mantener trozos ≤150 líneas.
//  Usa los mismos dobles, fixtures y sin red.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Exploradores HF y Civitai · catálogo", .serialized, .estadoDePruebaPropio)
@MainActor
struct ExploradorCatalogoTests {
    let soporte = ExploradorTests()

    @Test("Civitai: checkpoint y permisos comerciales como array")
    func buscarCivitai() async throws {
        let registro = Registro()
        let almacen = AlmacenExplorador(cliente: soporte.cliente(
            fixtures: [(.explorar, "civitai_buscar_exito")], registro: registro
        ))
        await almacen.buscar(proveedor: .civitai, consulta: "flux",
                             filtros: FiltrosExplorador(checkpoint: .trained,
                                                        permisosComerciales: ["Image"]))
        #expect(almacen.civitai.fase == .listo)
        let permisos = try #require(almacen.civitai.items.first?.permisosCivitai)
        #expect(permisos.allowCommercialUse.count == 5)
        let envios = registro.snapshot().stdin
        let busqueda = try #require(envios.last) // el primero es la carga de enums
        let filtros = try #require(soporte.json(busqueda)["filtros_civitai"] as? [String: Any])
        #expect(filtros["checkpoint_type"] as? String == "Trained")
        #expect(filtros["nsfw"] == nil)
        #expect(filtros["allow_commercial_use"] as? [String] == ["Image"])
    }

    @Test("HF admite apps locales fuera de las sugerencias y descarta etiquetas inseguras")
    func appsHFPersonalizadas() throws {
        let filtros = FiltrosExplorador(apps: ["custom-runtime", "ollama", "bad app", "../x"])
        let solicitud = SolicitudesCatalogo.buscar(proveedor: .hf, consulta: "modelo", cursor: nil,
                                                   filtros: filtros)
        #expect(solicitud.filtrosHf.apps == ["custom-runtime", "ollama"])
        #expect(SolicitudesCatalogo.appHFValida("custom-runtime") == "custom-runtime")
        #expect(SolicitudesCatalogo.appHFValida("bad app") == nil)
    }

    @Test("401 y 429 se convierten en fases distintas con causa")
    func limites() async throws {
        var objeto401 = try soporte.objeto("hf_buscar_exito")
        objeto401["estado"] = "requiere_cuenta"
        let datos401 = try Fixture.datos(objeto401)
        let cliente401 = ClienteCatalogo(ejecutor: EjecutorRegistro(registro: Registro()) { _ in
            RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: datos401)
        })
        let solicitud = SolicitudesCatalogo.buscar(proveedor: .hf, consulta: "x",
                                                   cursor: nil, filtros: FiltrosExplorador())
        do {
            _ = try await cliente401.explorar(solicitud)
            Issue.record("401 debía convertirse en error de cuenta")
        } catch let error as ErrorCatalogo {
            #expect(error == .cuenta(mensaje: "El proveedor exige cuenta o condiciones aceptadas."))
        }

        var objeto429 = try soporte.objeto("hf_buscar_exito")
        objeto429["estado"] = "rate_limit"
        objeto429["retry_after_s"] = 12
        let datos429 = try Fixture.datos(objeto429)
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(
            ejecutor: EjecutorRegistro(registro: Registro()) { _ in
                RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: datos429)
            }))
        await almacen.buscar(proveedor: .hf, consulta: "x", filtros: FiltrosExplorador())
        #expect(almacen.hf.fase == .limite(reintentarEn: 12))
    }

    @Test("Planificar solo prepara el plan: nunca se envía una orden de ejecución")
    func planificar() async throws {
        let registro = Registro()
        let clientePlan = ClienteCatalogo(ejecutor: EjecutorRegistro(registro: registro) { orden in
            guard case .planificar = orden else { throw DobleAlmacenError.sinRespuesta(orden) }
            return try respuestaFixture(orden, "plan_exito").get()
        })
        let ficha = try Fixture.decodificar(RespuestaExplorar.self, "hf_ficha_exito")
        let item = try #require(ficha.items.first)
        let almacen = AlmacenExplorador(cliente: clientePlan)
        await almacen.planificar(proveedor: .hf, item: item)
        #expect(almacen.plan.fase == .listo)
        #expect(almacen.plan.respuesta?.estado == .listo)
        let ordenes = registro.snapshot().ordenes
        #expect(ordenes.count == 1)
        guard case let .planificar(entrada) = try #require(ordenes.first) else {
            Issue.record("La orden debía ser planificar")
            return
        }
        let entradaJson = try #require(try JSONSerialization.jsonObject(with: Data(entrada.utf8)) as? [String: Any])
        #expect(entradaJson["origen"] as? String == "hf")
        #expect(entradaJson["repo"] as? String == item.id)
        #expect(entradaJson["revision"] as? String == item.revision)
    }

    @Test("La ficha de versión Civitai no admite un modelo inventado ni texto libre")
    func fichaVersionCivitaiCerrada() throws {
        let solicitud = try #require(SolicitudesCatalogo.fichaVersionCivitai(versionId: "00128713"))
        #expect(solicitud.referencia.modeloId == nil)
        #expect(solicitud.referencia.versionId == "128713")
        #expect(SolicitudesCatalogo.fichaVersionCivitai(versionId: "128713/../../x") == nil)
        #expect(SolicitudesCatalogo.fichaVersionCivitai(versionId: "0") == nil)
    }

    @Test("La falta de una versión solo prepara el plan tras pedirlo y no descarga")
    func prepararB2DesdeVersionDeReceta() async throws {
        let registro = Registro()
        let cliente = ClienteCatalogo(ejecutor: EjecutorRegistro(registro: registro) { orden in
            switch orden {
            case .explorar:
                return RespuestaRunner(orden: orden, codigoSalida: 0,
                                       datos: try Fixture.datos("civitai_ficha"))
            case .planificar:
                return try respuestaFixture(orden, "plan_exito").get()
            default:
                throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let almacen = AlmacenExplorador(cliente: cliente)
        let plan = await almacen.prepararPlanB2Civitai(versionId: "128713")
        #expect(plan.fase == .listo)
        #expect(plan.respuesta?.estado == .listo)

        let snapshot = registro.snapshot()
        #expect(snapshot.ordenes.count == 2)
        guard case .explorar = try #require(snapshot.ordenes.first) else {
            Issue.record("La primera operación debía ser explorar")
            return
        }
        let datosSolicitud = try #require(snapshot.stdin.first)
        let objetoSolicitud = try soporte.json(datosSolicitud)
        let referencia = try #require(objetoSolicitud["referencia"] as? [String: Any])
        #expect(referencia["modelo_id"] == nil || referencia["modelo_id"] is NSNull)
        #expect((referencia["version_id"] as? Int).map(String.init) == "128713"
                || referencia["version_id"] as? String == "128713")
        guard case let .planificar(entrada) = try #require(snapshot.ordenes.last) else {
            Issue.record("La segunda operación debía preparar el plan")
            return
        }
        let cuerpo = try #require(try JSONSerialization.jsonObject(with: Data(entrada.utf8)) as? [String: String])
        #expect(cuerpo["modelo"] == "4384")
        #expect(cuerpo["version"] == "128713")
        #expect(cuerpo["archivo"] == "93211")
    }
}
