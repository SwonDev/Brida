//
//  MotorLMStudioTests.swift
//
//  La fila del motor externo conserva lo que publica el backend (prioridad última,
//  carpeta de modelos, aviso y app) y la apertura solo acepta un bundle `.app`
//  absoluto. Nada abre LM Studio al construir la fila.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("LM Studio externo y de última prioridad", .estadoDePruebaPropio)
@MainActor
struct MotorLMStudioTests {
    private func fila(_ datos: Data) throws -> FilaMotor {
        let respuesta = try JSONDecoder().decode(RespuestaMotores.self, from: datos)
        let filas = MotorDatos.filas(respuesta)
        return try #require(filas.first { $0.id == "lmstudio" })
    }

    private func respuesta(
        estado: String = "en marcha",
        mensaje: String = "En marcha con 2 modelos disponibles.",
        modelos: [String] = ["publisher/modelo", "otro/modelo"],
        enTroncal: Bool = true,
        aviso: String? = nil,
        app: String? = "/Applications/Bionic.app"
    ) -> Data {
        let modelosJSON = modelos.map {
            #"{"id":"\#($0)","nombre":"\#($0)","modalidad":"texto","modalidades":["texto"],"vision":false,"fuente":"lmstudio"}"#
        }.joined(separator: ",")
        let avisoJSON = aviso.map { #""aviso_almacenamiento":"\#($0)","# } ?? ""
        return Data("""
        {
          "version_contrato": 1,
          "capturado": "2026-12-03T10:00:00+00:00",
          "motores": [{
            "id": "lmstudio",
            "version_instalada": "0.3.31",
            "version_disponible": null,
            "origen_oficial": "https://lmstudio.ai",
            "sha256": null,
            "estado": "\(estado)",
            "estado_servicio": "\(estado) · \(mensaje)",
            "salud": null,
            "canal": "estable",
            "canal_motivo": null,
            "verificacion": null,
            "comprobado": "2026-12-03T10:00:00+00:00",
            "actualizacion_pendiente": null,
            "modelos_compatibles": [\(modelos.map { #""\#($0)""# }.joined(separator: ","))],
            "modalidades": ["texto"],
            "tipo": "motor",
            "alias": [],
            "modelos": [\(modelosJSON)],
            "modelos_conocidos": [],
            "instalable": false,
            "motivo_no_instalable": "Brida solo lo detecta.",
            "gestion": "servicio-externo",
            "externo": true,
            "prioridad": "ultima",
            "mensaje": "\(mensaje)",
            "modelos_dir": "/Volumes/DiscoExterno/AI/lmstudio",
            "modelos_en_troncal": \(enTroncal),
            "app_ruta": \(app.map { #""\#($0)""# } ?? "null"),
            \(avisoJSON)
            "aviso_abrir": "Abre LM Studio (Bionic) y su servidor en 127.0.0.1:1234. Brida no lo abre por su cuenta.",
            "abrir_app": \(app == nil ? "false" : "true")
          }],
          "error": null
        }
        """.utf8)
    }

    @Test("La fila externa se marca como última prioridad y no ofrece instalar")
    func filaExterna() throws {
        let fila = try fila(respuesta())
        #expect(fila.externo)
        #expect(fila.prioridadUltima)
        #expect(fila.instalable == false)
        #expect(!fila.permitePropuestaInstalacion)
        #expect(fila.versionInstalada == "0.3.31")
        #expect(fila.mensajeExterno == "En marcha con 2 modelos disponibles.")
        #expect(fila.modelosB23.map(\.id) == ["publisher/modelo", "otro/modelo"])
    }

    @Test("La carpeta de modelos y su aviso se muestran tal cual los publica el backend")
    func carpetaYaviso() throws {
        let fila = try fila(respuesta(
            enTroncal: false,
            aviso: "LM Studio guarda sus modelos en /Users/usuario-prueba/.lmstudio/models, en el disco interno del Mac."))
        #expect(fila.modelosDir == "/Volumes/DiscoExterno/AI/lmstudio")
        #expect(fila.modelosEnTroncal == false)
        #expect(fila.avisoAlmacenamiento?.contains("disco interno") == true)
        #expect(fila.puedeAbrirApp)
        #expect(fila.appRuta == "/Applications/Bionic.app")
    }

    @Test("Sin app no hay botón de abrir")
    func sinApp() throws {
        let fila = try fila(respuesta(app: nil))
        #expect(!fila.puedeAbrirApp)
        #expect(fila.appRuta == nil)
    }

    @Test("Los estados en español llegan a la fila")
    func estados() throws {
        for (estado, texto) in [
            ("apagado", "LM Studio está apagado."),
            ("sin modelos", "LM Studio está en marcha, pero no tiene ningún modelo disponible."),
            ("error de conexión", "Error de conexión con LM Studio."),
        ] {
            let fila = try fila(respuesta(estado: estado, mensaje: texto, modelos: []))
            #expect(fila.presentacionEstado().texto == "Instalado", "apagado o sin modelos no es un fallo del motor")
            #expect(fila.mensajeExterno == texto)
        }
    }

    @Test("El nombre presentable es «LM Studio (externo)», nunca el id crudo")
    func nombrePresentable() {
        #expect(NombreModelo.motorPresentable("lmstudio") == "LM Studio (externo)")
        #expect(NombreModelo.motorPresentable("bionic") == "LM Studio (externo)")
    }

    @Test("La ayuda del inventario explica el uso del motor externo")
    func ayudaInventarioExterno() throws {
        let fila = try fila(respuesta())
        let ayuda = ListaMotores.ayudaFila(fila) { $0 }
        #expect(ayuda.contains("Tipo: Motor"))
        #expect(ayuda.contains("Motor externo de última prioridad: Brida lo detecta, adopta sus modelos y reenvía las peticiones."))
    }

    @Test("Solo se abre un bundle .app absoluto y existente")
    func aperturaSegura() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("lmstudio-pruebas-\(UUID().uuidString)", isDirectory: true)
        let app = raiz.appendingPathComponent("Bionic.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }

        #expect(AperturaLMStudio.urlSegura(app.path) == app.standardizedFileURL)
        #expect(AperturaLMStudio.urlSegura("lms") == nil)
        #expect(AperturaLMStudio.urlSegura("open -a Bionic") == nil)
        #expect(AperturaLMStudio.urlSegura("/Applications/NoExiste.app") == nil)
        #expect(AperturaLMStudio.urlSegura(app.path + "/Contents") == nil)
        #expect(!AperturaLMStudio.abrir("lms"))
        #expect(!AperturaLMStudio.abrir("open -a Bionic"))
    }

    @Test("Construir la fila no abre nada; el botón es la única vía")
    func noAbreAlConstruir() throws {
        var llamadas = 0
        let _ = BotonAbrirLMStudio(
            rutaApp: "/Applications/Bionic.app",
            aviso: "aviso",
            abrir: { _, _ in llamadas += 1; return true })
        #expect(llamadas == 0)
        let fila = try fila(respuesta())
        #expect(fila.puedeAbrirApp)
        #expect(llamadas == 0)
    }
}
