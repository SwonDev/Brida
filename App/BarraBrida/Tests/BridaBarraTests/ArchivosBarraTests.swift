import Foundation
import Testing
@testable import BarraBrida

@Suite("Archivos de estado", .estadoDePruebaPropio)
struct ArchivosBarraTests {
    @Test func descargasRealesDelMenu() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let descargas = ArchivosBarra.descargas(prueba.rutas)
        #expect(descargas.count == 2)
        let activa = try #require(descargas.first { $0.enCurso })
        #expect(activa.porcentaje == 67)
        #expect(activa.archivoTexto == "s3.safetensors")
        #expect(activa.destinoCorto == "DiscoTrabajo/AI/huggingface")
        #expect(activa.bytesTexto == "27,1 GB de 40,2 GB")
        #expect(descargas.filter(\.terminada).count == 1)
        #expect(!descargas.contains { $0.pausada })
    }

    @Test func vigilanteConAvisosReales() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let procesos = ProcesosFake()
        let vigilante = ArchivosBarra.vigilante(prueba.rutas, procesos: procesos)
        #expect(vigilante.avisos.count == 5)
        #expect(vigilante.historial.count == 3)
        #expect(vigilante.sueltos.isEmpty)
        #expect(vigilante.ultima != nil)
        #expect(vigilante.avisos.contains { $0.texto.contains("no se completó") })
        #expect(!vigilante.avisos.contains { $0.id.contains("programada") })
        let h3 = try #require(vigilante.avisos.first { $0.id == "pruebas_pesadas:agotado:h3video" })
        #expect(h3.casoReintento == "h3video")
        #expect(h3.chatRecarga == nil)
        let recarga = try #require(vigilante.avisos.first { $0.id == "pruebas_pesadas:recarga:inkling-2-mini" })
        #expect(recarga.casoReintento == nil)
        #expect(recarga.chatRecarga == "inkling-2-mini")
        let disco = try #require(vigilante.avisos.first { $0.id == "discotrabajo:disco" })
        #expect(disco.casoReintento == nil)
        #expect(disco.chatRecarga == nil)
        #expect(vigilante.historial.first?.texto.contains("b12858") == true)
    }

    @Test("Un volumen que ya no existe no tiene avisos vivos")
    func avisosDeVolumenMuerto() {
        let avisos = ArchivosBarra.avisos(de: [
            "ausente": ["severidad": "aviso", "texto": "DiscoTrabajo tiene 34 GB libres; las descargas nuevas esperan."],
            "montado": ["severidad": "aviso", "texto": "/Volumes/DiscoExterno tiene 24 GB libres; las descargas nuevas esperan."],
            "sin-volumen": ["severidad": "aviso", "texto": "El motor que fijaste sigue fallando."],
        ])
        let filtrados = ArchivosBarra.descartarVolumenMuerto(avisos, montados: ["discoexterno"])
        #expect(Set(filtrados.map(\.id)) == ["montado", "sin-volumen"])
        // El texto visible puede estar en otro idioma: manda el volumen leído al abrir el archivo.
        let traducido = AvisoBarra(id: "ausente", texto: "DiscoTrabajo has 34 GB free", severidad: "aviso",
                                   fecha: nil, accion: nil, volumen: "DiscoTrabajo")
        #expect(ArchivosBarra.descartarVolumenMuerto([traducido], montados: ["discoexterno"]).isEmpty)
    }

    @Test("El nombre de disco.json sin volumen montado no pasa el filtro")
    func nombreDiscoSinVolumenNoCuenta() throws {
        let fantasma = "VolumenFantasma-\(UUID().uuidString)"
        #expect(!ArchivosBarra.volumenExiste(fantasma))
        // Ni con «conectado: true» ni sin dato: el nombre solo cuenta si /Volumes/<nombre> existe.
        let conectado = ArchivosBarra.volumenesMontados(inventario: nil, nombreDisco: fantasma,
                                                        discoConectado: true)
        #expect(conectado?.contains(fantasma.lowercased()) == false)
        let sinDato = ArchivosBarra.volumenesMontados(inventario: nil, nombreDisco: fantasma,
                                                      discoConectado: nil)
        #expect(sinDato?.contains(fantasma.lowercased()) == false)
        let desconectado = ArchivosBarra.volumenesMontados(inventario: nil, nombreDisco: fantasma,
                                                            discoConectado: false)
        #expect(desconectado?.contains(fantasma.lowercased()) == false)
    }

    @Test func historialConIdsRepetidosMantieneFilasUnicas() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vigilante-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let datos = """
        {"historial_avisos":[
          {"id":"mismo","texto":"Primero","desde":1796028481},
          {"id":"mismo","texto":"Segundo","desde":1796028490}
        ]}
        """
        try Data(datos.utf8).write(to: url)
        let avisos = ArchivosBarra.historialAvisos(url)
        #expect(avisos.count == 2)
        #expect(Set(avisos.map(\.id)).count == 2)
        #expect(avisos.first?.texto == "Segundo")
    }

    @Test func detectadosConFormatoYVision() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let detectados = ArchivosBarra.detectados(prueba.rutas)
        #expect(detectados.count == 8)
        let inkblot = try #require(detectados.first { $0.repo == "Ex0bit/Inkblot-2-mini" })
        #expect(inkblot.meta == "20,2 GB · Hugging Face · visión")
    }

    @Test func cuentasSinMostrarElUsuario() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let cuentas = ArchivosBarra.cuentas(prueba.rutas)
        #expect(cuentas.count == 2)
        #expect(cuentas.first { $0.clave == "hf" }?.vinculada == true)
        #expect(cuentas.first { $0.clave == "civitai" }?.vinculada == false)
        #expect(cuentas.first { $0.clave == "hf" }?.accion == "Desvincular")
    }

    @Test func modelosDeImagenSegunSalud() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let red = RedFake(escuchando: [8901], imagenes: [8901])
        let modelos = await ArchivosBarra.modelosImagen(prueba.rutas, red: red)
        #expect(modelos.count == 1)
        #expect(modelos.first?.activo == true)
        #expect(modelos.first?.segundosPorImagen == 12.5)
    }
}
