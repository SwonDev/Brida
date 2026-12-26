//
//  ModeloOficialEstudioTests.swift — Ideogram 4.6: ofrecerlo sin tenerlo, generar y editar por vueltas
//

import AppKit
import CryptoKit
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Modelo oficial de una plantilla de imagen", .estadoCompartidoEnSerie) @MainActor
struct ModeloOficialEstudioTests {
    static let idModelo = "diffusion_models/ideogram_4.6_int8_convrot.safetensors"

    static func recursos(instalado: Bool, otro: Bool = true, motor: Bool = true) -> Data {
        let huella = String(repeating: "a", count: 64)
        let ideogram = #"{"id": "\#(idModelo)", "carpeta": "diffusion_models", "motor": "comfyui", "nombre": "ideogram_4.6_int8_convrot", "sha256": "\#(huella)", "familia": "ideogram46", "bytes": 9588217306, "plantillas": ["ideogram46-txt2img@v1", "ideogram46-edicion@v1"], "verificado": true}"#
        let sdxl = #"{"id": "checkpoints/base.safetensors", "carpeta": "checkpoints", "motor": "comfyui", "nombre": "base", "sha256": "\#(huella)", "familia": "sdxl", "plantillas": ["sdxl-txt2img@v1"], "verificado": true}"#
        let oficial = #"{"nombre": "Ideogram 4.6", "archivo": "ideogram_4.6_int8_convrot.safetensors", "repo": "ideogram-ai/Ideogram-4.6-dev-Comfy", "bytes": 9588217306, "licencia": {"nombre": "Ideogram 4.6 Non-Commercial", "url": "https://huggingface.co/ideogram-ai/Ideogram-4.6-dev-Comfy", "uso_comercial": "no", "acceso": true}}"#
        let comunes = #""pasos": {"tipo": "entero", "min": 1, "max": 60, "defecto": 12}, "sampler": {"tipo": "lista", "valores": ["euler", "uni_pc"], "defecto": "euler"}, "redactar": {"tipo": "booleano", "defecto": true}, "seed": {"tipo": "semilla"}"#
        return Data(#"""
        {"version_contrato": 1, "recursos": [\#([otro ? sdxl : nil, instalado ? ideogram : nil].compactMap { $0 }.joined(separator: ","))],
         "plantillas": [
          {"id": "sdxl-txt2img", "version": 1, "motor": "comfyui", "tipo": "imagen", "modo": "txt2img", "familias": ["sdxl"], "admite_negativo": true,
           "parametros": {"ancho": {"tipo": "entero", "min": 256, "max": 2048, "defecto": 1024}, "alto": {"tipo": "entero", "min": 256, "max": 2048, "defecto": 1024}}},
          {"id": "ideogram46-txt2img", "version": 1, "motor": "comfyui", "tipo": "imagen", "modo": "txt2img", "familias": ["ideogram46"], "modelo_oficial": \#(oficial),
           "parametros": {"ancho": {"tipo": "entero", "min": 256, "max": 2048, "multiplo": 16, "defecto": 1024}, "alto": {"tipo": "entero", "min": 256, "max": 2048, "multiplo": 16, "defecto": 1024}, \#(comunes)}},
          {"id": "ideogram46-edicion", "version": 1, "motor": "comfyui", "tipo": "imagen", "modo": "img2img", "familias": ["ideogram46"], "modelo_oficial": \#(oficial),
           "entradas_requeridas": ["imagen"], "parametros": {"megapixeles": {"tipo": "de_entrada", "entrada": "imagen", "min": 0.25, "max": 2.25}, \#(comunes)}}],
         "motores": {"comfyui": {"instalado": \#(motor), "aplica_lora": true}}}
        """#.utf8)
    }

    struct Entorno {
        let almacen: AlmacenEstudio
        let ejecutor: EjecutorColaEstudioPrueba
        let raiz: URL

        func cerrar() {
            almacen.detenerObservador()
            almacen.tareaGuardadoCola?.cancel()
            try? FileManager.default.removeItem(at: raiz)
        }

        func peticion() throws -> [String: Any] {
            let cuerpo = try #require(ejecutor.generaciones.last)
            return try #require(try JSONSerialization.jsonObject(with: cuerpo) as? [String: Any])
        }
    }

    static func entorno(_ datos: Data) throws -> Entorno {
        let ejecutor = EjecutorColaEstudioPrueba(recursosJSON: datos)
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("oficial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let almacen = AlmacenEstudio(cliente: BackendCliente(ejecutor: ejecutor), raizGaleria: raiz, firmador: FirmadorFalsoBrida(),
                                     estilos: AlmacenEstilosEstudio(soloMemoria: true),
                                     repositorioColaEstudio: RepositorioColaEstudio(directorio: raiz.appendingPathComponent("cola")),
                                     almacenRecuperacion: AlmacenRecuperacionEstudio(directorio: raiz.appendingPathComponent("recuperacion")))
        almacen.cargarColaEstudio()
        almacen.loteDePlantilla = { AlmacenLoteDescarga(lote: $0, cliente: BackendCliente(ejecutor: ejecutor)) }
        almacen.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
        almacen.carga = .listo
        almacen.modalidad = .imagen
        return Entorno(almacen: almacen, ejecutor: ejecutor, raiz: raiz)
    }

    /// Una generación guardada: su receta y su imagen, como las deja el backend.
    static func generacion(_ id: String, en raiz: URL, modo: String, desde: String? = nil, hora: Int,
                           prompt: String = "un cambio", lados: (Int, Int) = (64, 48)) throws -> EntradaGaleria {
        let carpeta = raiz.appendingPathComponent("imagen/2026-12-20/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let salida = carpeta.appendingPathComponent("salida.png")
        let mapa = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: lados.0, pixelsHigh: lados.1, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        try #require(mapa.representation(using: .png, properties: [:])).write(to: salida)
        let edita = modo == "img2img"
        let plantilla: [String: Any] = ["id": edita ? "ideogram46-edicion" : "ideogram46-txt2img", "version": 1]
        let parametros: [String: Any] = edita ? ["pasos": 12, "redactar": false] : ["ancho": 64, "alto": 48, "pasos": 12]
        var receta: [String: Any] = [
            "tipo": "imagen", "modo": modo, "motor_id": "comfyui", "modelo": ["id": idModelo], "prompt": prompt,
            "plantilla": plantilla, "parametros": parametros,
            "salidas": [["ruta": salida.path, "mime": "image/png"]], "terminada": "2026-12-20 10:0\(hora):00",
            "metricas": ["resolucion": "\(lados.0)x\(lados.1)"]]
        if let desde {
            // Con la huella de verdad, como la escribe el servicio: sin ella no se repone. Un archivo que no existe no la tiene.
            let datos = try? Data(contentsOf: URL(fileURLWithPath: desde))
            let huella = datos.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "x"
            receta["entradas"] = [["rol": "imagen", "ruta": desde, "sha256": huella, "bytes": datos?.count ?? 1]]
        }
        try JSONSerialization.data(withJSONObject: receta).write(to: carpeta.appendingPathComponent("receta.json"))
        return try #require(GaleriaGeneraciones.leer(raiz: raiz).first { $0.id == id })
    }

    @Test("Sin descargar se ofrece en su modo, no se deja generar y al terminar queda elegido")
    func ofrecido() async throws {
        let e = try Self.entorno(Self.recursos(instalado: false))
        defer { e.cerrar() }
        let a = e.almacen
        #expect(a.plantillasPorInstalar.map(\.referencia) == ["ideogram46-txt2img@v1"])
        a.elegirModelo("plantilla:ideogram46-txt2img@v1")
        #expect(a.plantillaPorInstalar?.modeloOficial?.licencia?.usoComercial == .no)
        #expect(a.motivoBloqueo == TextosZona02c.t("estudio.oficial.por-descargar", "Ideogram 4.6"))
        a.elegirModo(.img2img)
        #expect(a.modeloId == "plantilla:ideogram46-edicion@v1")

        // La descarga acaba: el inventario ya trae el modelo.
        let nuevo = EjecutorColaEstudioPrueba(recursosJSON: Self.recursos(instalado: true))
        let b = AlmacenEstudio(cliente: BackendCliente(ejecutor: nuevo), raizGaleria: e.raiz, firmador: FirmadorFalsoBrida(),
                               repositorioColaEstudio: RepositorioColaEstudio(directorio: e.raiz.appendingPathComponent("otra")))
        b.recursos = a.recursos
        b.elegirModelo("plantilla:ideogram46-txt2img@v1")
        await b.usarModeloOficialDescargado()
        #expect(b.modeloId == Self.idModelo && b.plantillasPorInstalar.isEmpty)
        #expect(b.plantilla?.modeloOficial?.licencia?.nombre == "Ideogram 4.6 Non-Commercial")
    }

    @Test("Sin ningún modelo ni el motor del que se ofrece, se propone instalar lo que falta en vez de un formulario inútil", arguments: [
        (false, false, true), (false, true, false), (true, false, false),
    ])
    func sinNadaInstalado(otro: Bool, motor: Bool, faltaTodo: Bool) throws {
        let e = try Self.entorno(Self.recursos(instalado: false, otro: otro, motor: motor))
        defer { e.cerrar() }
        #expect(e.almacen.sinModeloNiMotorDeImagen == faltaTodo)
        // El pie dice lo mismo que la pantalla: no manda descargar un modelo que no se puede elegir.
        if !otro { e.almacen.elegirModelo("plantilla:ideogram46-txt2img@v1") }
        #expect((e.almacen.motivoBloqueo == TextosZona02c.t("estudio.sin-modelo-compatible-titulo")) == faltaTodo)
    }

    @Test("Con otro modelo elegido la oferta no cambia nada; uno sin uso comercial no sale elegido de entrada en ningún modo")
    func seleccionInicial() async throws {
        let e = try Self.entorno(Self.recursos(instalado: false))
        defer { e.cerrar() }
        await e.almacen.cargar(forzar: true)
        #expect(e.almacen.modeloId == "checkpoints/base.safetensors")
        let vacio = try Self.entorno(Self.recursos(instalado: false, otro: false))
        defer { vacio.cerrar() }
        await vacio.almacen.cargar(forzar: true)
        #expect(vacio.almacen.modeloId.isEmpty && vacio.almacen.recomendado == nil, "sin el plan, lo elige la persona")
        vacio.almacen.elegirModo(.img2img)
        #expect(vacio.almacen.modeloId.isEmpty)
    }

    /// El plan que da el servicio en un Mac de 128 GB: el capaz pide aceptar una licencia y el ligero, no.
    private struct EjecutorConPlan: EjecutorBackend {
        let recursos: Data

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            let datos: Data
            switch orden {
            case .generarRecursos: datos = recursos
            case let .puestaEnMarchaPlan(capacidades, _, ligeras):
                #expect(capacidades == [.imagen])
                datos = try Fixture.datos(ligeras.isEmpty ? "plan_imagen_capaz" : "plan_imagen_ligera")
            default: throw RunnerError.procesoNoDisponible
            }
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        }
    }

    @Test("Sin modelos de imagen, el primero es el de la puesta en marcha que no pide cuenta ni licencia; los demás, después")
    func recomendadoDeEntrada() async throws {
        let base = try Self.entorno(Self.recursos(instalado: false, otro: false))
        defer { base.cerrar() }
        let a = AlmacenEstudio(cliente: BackendCliente(ejecutor: EjecutorConPlan(recursos: Self.recursos(instalado: false, otro: false))),
                               raizGaleria: base.raiz, firmador: FirmadorFalsoBrida(),
                               repositorioColaEstudio: RepositorioColaEstudio(directorio: base.raiz.appendingPathComponent("otra")))
        await a.cargar(forzar: true)
        let recomendado = try #require(a.recomendado)
        #expect(recomendado.nombre == "FLUX.2 Klein 4B" && recomendado.licencia == "Apache 2.0")
        #expect(recomendado.condicion == nil && recomendado.ligera && recomendado.bytes == 4_619_699_951)
        #expect(a.eligeRecomendado && a.plantillaPorInstalar == nil)
        #expect(a.motivoBloqueo == TextosZona02c.t("estudio.oficial.por-descargar", "FLUX.2 Klein 4B"))
        #expect(a.plantillasPorInstalar.map(\.referencia) == ["ideogram46-txt2img@v1"], "el restringido sigue en el menú")
        a.cargarColaEstudio()
        #expect(a.eligeRecomendado, "un borrador sin modelo no quita lo ofrecido")
        a.modalidad = .video
        a.modalidad = .imagen
        #expect(a.eligeRecomendado, "al volver a Imagen sigue ofreciéndose")
        a.elegirModelo("plantilla:ideogram46-txt2img@v1")
        #expect(!a.eligeRecomendado && a.nombrePorDescargar == "Ideogram 4.6")
    }

    @Test("Al volver a Imagen con un borrador vacío sale el modelo instalado y no uno por descargar")
    func borradorVacioConModelo() async throws {
        let e = try Self.entorno(Self.recursos(instalado: false))
        defer { e.cerrar() }
        let a = e.almacen
        a.modalidad = .video
        a.cargarColaEstudio()
        await a.cargar(forzar: true)
        a.modalidad = .imagen
        #expect(a.modeloId == "checkpoints/base.safetensors")
    }

    @Test("Ampliar sin modelo es una elección: al volver a Imagen no se cambia por uno instalado")
    func ampliarSinModelo() throws {
        let e = try Self.entorno(Fixture.datos("estudio_recursos_reales"))
        defer { e.cerrar() }
        let a = e.almacen
        a.cargarColaEstudio()
        a.modoImagen = .upscale
        try #require(a.plantillaSinModelo != nil && !a.modelos.isEmpty)
        a.modeloId = ""
        a.modalidad = .video
        a.modalidad = .imagen
        #expect(a.modoImagen == .upscale && a.modeloId.isEmpty)
    }

    @Test("Al generar se envía lo que declara la plantilla, con la redacción como sí o no")
    func parametros() async throws {
        let e = try Self.entorno(Self.recursos(instalado: true))
        defer { e.cerrar() }
        let a = e.almacen
        a.elegirModelo(Self.idModelo)
        await a.resolverComponentesAhora()
        #expect(a.parametros.redactar)
        a.parametros.redactar = false
        a.prompt = "Un cartel de feria"
        await a.generar()
        a.detenerObservador()
        let enviados = try #require(try e.peticion()["parametros"] as? [String: Any])
        #expect(enviados["redactar"] as? Bool == false)
        #expect(Set(enviados.keys).isSubset(of: ["ancho", "alto", "pasos", "sampler", "redactar", "seed"]))
        #expect(a.snapshotActual()?.imagen?.parametros.redactar == false)
    }

    @Test("Seguir editando encadena las vueltas y envía el último resultado, sin tamaño")
    func vueltas() async throws {
        let e = try Self.entorno(Self.recursos(instalado: true))
        defer { e.cerrar() }
        let a = e.almacen
        let foto = e.raiz.appendingPathComponent("entradas/x/entrada.png")
        try FileManager.default.createDirectory(at: foto.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: foto)
        let primera = try Self.generacion("a1", en: e.raiz, modo: "img2img", desde: foto.path, hora: 1)
        let segunda = try Self.generacion("a2", en: e.raiz, modo: "img2img", desde: primera.imagen.path, hora: 2)
        let suelta = try Self.generacion("a3", en: e.raiz, modo: "txt2img", hora: 3)
        a.galeria = GaleriaGeneraciones.leer(raiz: e.raiz)

        let cadena = VersionImagen.de(segunda, en: a.galeria)
        #expect(cadena.map(\.clase) == [.partida, .generada, .generada])
        #expect(cadena.dropFirst().map(\.id) == ["a1", "a2"] && cadena[0].ruta.hasSuffix("entradas/x/entrada.png"))
        #expect(VersionImagen.de(suelta, en: a.galeria).map(\.id) == ["a3"])
        #expect(segunda.resolucion == "64×48")

        a.elegirModelo(Self.idModelo)
        a.prompt = "lo anterior"
        #expect(a.puedeSeguirEditando(segunda))
        a.seguirEditando(segunda)
        await a.resolverComponentesAhora()
        #expect(a.modoImagen == .img2img && a.modeloId == Self.idModelo && a.prompt.isEmpty)
        #expect(a.entradaImagen?.ruta == segunda.imagen.path)
        #expect(a.ajustarParaQueQuepa() == TextosZona02c.t("estudio.imagen.tamano-de-entrada"))
        a.prompt = "Cambia el cielo a noche"
        await a.generar()
        a.detenerObservador()
        let peticion = try e.peticion()
        let parametros = try #require(peticion["parametros"] as? [String: Any])
        #expect(Set(parametros.keys).isDisjoint(with: ["megapixeles", "ancho", "alto", "lote"]))
        #expect(((peticion["entradas"] as? [[String: Any]])?.first?["ruta"] as? String)?.hasSuffix("a2/salida.png") == true)
    }

    @Test("Un modelo sin plantilla de edición no ofrece seguir editando")
    func sinEdicion() throws {
        let e = try Self.entorno(Self.recursos(instalado: false))
        defer { e.cerrar() }
        let entrada = try Self.generacion("b1", en: e.raiz, modo: "txt2img", hora: 1)
        #expect(!e.almacen.puedeSeguirEditando(entrada))
    }
}
