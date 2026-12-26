//
//  HistorialEstructuradoTests.swift — detalle estructurado y nombres legibles
//
//  El backend publica `detalle_estructurado` (motor, modelo, duración, salidas y
//  estado) además del texto de compatibilidad. La app lo presenta con el formateador
//  único de nombres (`PresentacionEvento`) y cae al texto si faltan campos. Solo
//  lectura; nunca lanza nada.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Detalle estructurado del historial", .estadoDePruebaPropio)
struct HistorialEstructuradoTests {
    // MARK: - Decodificación del contrato

    @Test("El contrato decodifica detalle_estructurado completo y conserva el texto de compatibilidad")
    func decodificaCompleto() throws {
        let entrada = try decodificar(#"{"id":"trabajo:gen-1","fecha":"2026-11-28 10:00:00","tipo":"generacion","titulo":"Generación text2vid","objeto":"wan22-14b-t2v","resultado":"completado","job_id":"gen-1","fuente":"trabajo","detalle":"comfyui, wan22-14b-t2v, 3,5 s, 2 salidas","detalle_estructurado":{"motor":"comfyui","modelo":"wan22-14b-t2v","duracion_s":3.5,"salidas":2,"estado":"completado"}}"#)
        let d = try #require(entrada.detalleEstructurado)
        #expect(d.motor == "comfyui")
        #expect(d.modelo == "wan22-14b-t2v")
        #expect(d.duracionS == 3.5)
        #expect(d.salidas == 2)
        #expect(d.estado == "completado")
        #expect(entrada.detalle == "comfyui, wan22-14b-t2v, 3,5 s, 2 salidas")
    }

    @Test("Sin detalle_estructurado, la entrada conserva nil y el texto de compatibilidad")
    func sinEstructurado() throws {
        let entrada = try decodificar(#"{"id":"x","fecha":null,"tipo":"prueba","titulo":"T","objeto":null,"resultado":"completado","job_id":null,"fuente":"pruebas","detalle":"prueba de humo"}"#)
        #expect(entrada.detalleEstructurado == nil)
        #expect(entrada.detalle == "prueba de humo")
    }

    @Test("Un detalle_estructurado nulo equivale a ausente")
    func estructuradoNulo() throws {
        let entrada = try decodificar(#"{"id":"x","fecha":null,"tipo":"generacion","titulo":"T","objeto":null,"resultado":"completado","job_id":null,"fuente":"trabajo","detalle":"x","detalle_estructurado":null}"#)
        #expect(entrada.detalleEstructurado == nil)
    }

    @Test("Claves parciales conservan el resto y los campos ausentes quedan nil")
    func parciales() throws {
        let entrada = try decodificar(#"{"id":"x","fecha":null,"tipo":"generacion","titulo":"T","objeto":null,"resultado":"en_curso","job_id":null,"fuente":"trabajo","detalle":"x","detalle_estructurado":{"motor":"mflux","salidas":1}}"#)
        let d = try #require(entrada.detalleEstructurado)
        #expect(d.motor == "mflux")
        #expect(d.salidas == 1)
        #expect(d.modelo == nil)
        #expect(d.duracionS == nil)
        #expect(d.estado == nil)
    }

    @Test("Un objeto vacío decodifica sin campos y no tumba la entrada")
    func objetoVacio() throws {
        let entrada = try decodificar(#"{"id":"x","fecha":null,"tipo":"generacion","titulo":"T","objeto":"m","resultado":"completado","job_id":null,"fuente":"trabajo","detalle":"x","detalle_estructurado":{}}"#)
        let d = try #require(entrada.detalleEstructurado)
        #expect(d == DetalleGeneracionEstructurado())
    }

    @Test("Un tipo erróneo en detalle_estructurado descarta solo ese bloque")
    func tipoErroneo() throws {
        let entrada = try decodificar(#"{"id":"x","fecha":null,"tipo":"generacion","titulo":"T","objeto":null,"resultado":"completado","job_id":null,"fuente":"trabajo","detalle":"texto legado","detalle_estructurado":"comfyui, wan"}"#)
        #expect(entrada.detalleEstructurado == nil)
        #expect(entrada.detalle == "texto legado")
    }

    @Test("duracion_s nula deja el campo en nil y conserva el resto")
    func duracionNula() throws {
        let entrada = try decodificar(#"{"id":"x","fecha":null,"tipo":"generacion","titulo":"T","objeto":null,"resultado":"completado","job_id":null,"fuente":"trabajo","detalle":"x","detalle_estructurado":{"motor":"comfyui","duracion_s":null,"salidas":1}}"#)
        let d = try #require(entrada.detalleEstructurado)
        #expect(d.duracionS == nil)
        #expect(d.motor == "comfyui")
        #expect(d.salidas == 1)
    }

    @Test("La codificación usa la clave del backend duracion_s, no el nombre de la propiedad")
    func codificaClaveDelBackend() throws {
        let original = DetalleGeneracionEstructurado(motor: "comfyui", duracionS: 3.5, salidas: 2)
        let json = try String(decoding: JSONEncoder().encode(original), as: UTF8.self)
        #expect(json.contains("\"duracion_s\":3.5"))
        #expect(!json.contains("duracionS"))
        let ida = try JSONDecoder().decode(DetalleGeneracionEstructurado.self, from: Data(json.utf8))
        #expect(ida == original)
    }

    // MARK: - Detalle de generación

    @Test("El detalle presenta motor, modelo del catálogo, duración y salidas, sin «Completado»")
    func detalleEstructurado() {
        let entrada = generacion(
            detalle: DetalleGeneracionEstructurado(
                motor: "comfyui", modelo: "wan22-14b-t2v", duracionS: 3.5, salidas: 2, estado: "completado"))
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: ["wan22-14b-t2v": "Wan 2.2 14B T2V"])
                == "ComfyUI · Wan 2.2 14B T2V · 3,5 s · 2 salidas")
    }

    @Test("Un estado distinto de completado sí se muestra, en texto legible")
    func estadoNoCompletado() {
        let entrada = generacion(
            detalle: DetalleGeneracionEstructurado(motor: "mflux", estado: "en_curso"))
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: [:]) == "MFLUX · En curso")
    }

    @Test("Un modelo fuera del catálogo se presenta con su nombre visible, nunca con el id crudo")
    func modeloFueraDelCatalogo() {
        let entrada = generacion(detalle: DetalleGeneracionEstructurado(modelo: "nuevo-modelo-xyz"))
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: [:]) == "Nuevo Modelo Xyz")
    }

    @Test("Un modelo de archivo se presenta sin su extensión")
    func modeloDeArchivo() {
        let entrada = generacion(detalle: DetalleGeneracionEstructurado(modelo: "flux-dev.safetensors"))
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: [:]) == "Flux Dev")
    }

    @Test("Un motor de instalación conocido se presenta con su nombre de presentación")
    func motorConocido() {
        let entrada = generacion(detalle: DetalleGeneracionEstructurado(motor: "llamacpp", salidas: 1))
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: [:]) == "llama.cpp · 1 salida")
    }

    @Test("Sin estructura, la generación cae al texto (detalleGeneracion devuelve nil)")
    func sinEstructuraCaeAlTexto() {
        let entrada = EntradaHistorialOperaciones(
            id: "trabajo:gen-3", tipo: "generacion", titulo: "Generación",
            resultado: "completado", fuente: "trabajo", detalle: "comfyui, wan22-14b-t2v, 0 salidas")
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: [:]) == nil)
    }

    @Test("Una entrada estructurada sin ningún campo aprovechable cae al texto")
    func camposTodosVacios() {
        let entrada = generacion(detalle: DetalleGeneracionEstructurado())
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: [:]) == nil)
    }

    @Test("Campos con solo espacios no cuentan como aprovechables")
    func camposEnBlanco() {
        let entrada = generacion(detalle: DetalleGeneracionEstructurado(motor: "  ", modelo: ""))
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: [:]) == nil)
    }

    @Test("Solo las generaciones usan el detalle estructurado")
    func soloGeneraciones() {
        let entrada = EntradaHistorialOperaciones(
            id: "trabajo:inst-1", tipo: "instalacion_motor", titulo: "Instalación de motor",
            resultado: "completado", fuente: "trabajo",
            detalleEstructurado: DetalleGeneracionEstructurado(motor: "llamacpp"))
        #expect(PresentacionEvento.detalleGeneracion(entrada, nombresModelos: [:]) == nil)
    }

    // MARK: - Objeto del historial

    @Test("Generación: el objeto es el nombre del catálogo")
    func objetoGeneracionCatalogo() {
        let entrada = objeto(tipo: "generacion", "wan22-14b-t2v")
        #expect(PresentacionEvento.objetoHistorial(entrada, nombres: ["wan22-14b-t2v": "Wan 2.2 14B T2V"])?.nombre
                == "Wan 2.2 14B T2V")
    }

    @Test("Generación fuera del catálogo: nombre visible derivado del id")
    func objetoGeneracionSinCatalogo() {
        let entrada = objeto(tipo: "generacion", "wan22-14b-t2v")
        #expect(PresentacionEvento.objetoHistorial(entrada, nombres: [:])?.nombre == "Wan22 14B T2V")
    }

    @Test("Instalación de motor: «llamacpp b12777» se presenta como «llama.cpp b12777»")
    func objetoInstalacionMotor() {
        let entrada = objeto(tipo: "instalacion_motor", "llamacpp b12777")
        #expect(PresentacionEvento.objetoHistorial(entrada, nombres: [:])?.nombre == "llama.cpp b12777")
    }

    @Test("Instalación de motor con nombre propio: el motor se presenta y su versión se conserva")
    func objetoInstalacionMotorConNombre() {
        let entrada = objeto(tipo: "instalacion_motor", "haru-mlx c-7fe6b76")
        #expect(PresentacionEvento.objetoHistorial(entrada, nombres: [:])?.nombre == "Haru c-7fe6b76")
    }

    @Test("Archivo de pesos .safetensors: nombre visible y formato")
    func objetoSafetensors() {
        let entrada = objeto(tipo: "descarga", "flux-dev.safetensors")
        #expect(PresentacionEvento.objetoHistorial(entrada, nombres: [:]) == PresentacionEvento.ObjetoPresentado(nombre: "Flux Dev", formatos: ["safetensors"]))
    }

    @Test("Archivo de pesos .gguf: sin extensión y con su cuantización como insignia")
    func objetoGguf() {
        let entrada = objeto(tipo: "descarga", "qwen2.5-7b-instruct-Q4_K_M.gguf")
        #expect(PresentacionEvento.objetoHistorial(entrada, nombres: [:]) == PresentacionEvento.ObjetoPresentado(nombre: "Qwen2.5 7B Instruct", formatos: ["GGUF", "Q4_K_M"]))
    }

    @Test("Otro tipo de objeto se conserva tal cual")
    func objetoOtroTipo() {
        let entrada = objeto(tipo: "migracion", "runtimes-a-nvme")
        #expect(PresentacionEvento.objetoHistorial(entrada, nombres: [:])?.nombre == "runtimes-a-nvme")
    }

    @Test("Sin objeto no hay línea de objeto")
    func sinObjeto() {
        let entrada = EntradaHistorialOperaciones(id: "x", tipo: "generacion", titulo: "T",
                                                  resultado: "completado", fuente: "trabajo")
        #expect(PresentacionEvento.objetoHistorial(entrada, nombres: [:])?.nombre == nil)
    }

    // MARK: - Motores y nombres compartidos

    @Test("El nombre de motor sale del formateador único: conocidos, llamacpp y vacíos")
    func nombreDeMotor() {
        #expect(PresentacionEvento.motorPresentado("comfyui") == "ComfyUI")
        #expect(PresentacionEvento.motorPresentado("llamacpp") == "llama.cpp")
        #expect(PresentacionEvento.motorPresentado("omlx") == "oMLX")
        #expect(PresentacionEvento.motorPresentado(nil) == nil)
        #expect(PresentacionEvento.motorPresentado("   ") == nil)
    }

    @Test("Fila de Motores: etiqueta de accesibilidad con nombre de presentación, estado, versión y medida")
    func etiquetaFilaMotores() {
        let completa = ListaMotores.etiquetaAccesible(
            motor: "llama.cpp", estado: "Instalado", version: "b12777", medida: "tok/s: 518")
        #expect(completa == "llama.cpp, Instalado, b12777, tok/s: 518")

        let sinDatos = ListaMotores.etiquetaAccesible(
            motor: "ComfyUI", estado: "Ocioso", version: nil, medida: nil)
        #expect(sinDatos == "ComfyUI, Ocioso, versión sin dato")
    }

    @Test("Modelo de un motor: el nombre real se conserva; el id hecho nombre se presenta")
    func nombreDeModeloDeMotor() {
        #expect(PresentacionEvento.nombreDeModelo(nombre: "Ternary Bonsai 2.5 27B", id: "ternary-bonsai-2.5-27b")
                == "Ternary Bonsai 2.5 27B")
        #expect(PresentacionEvento.nombreDeModelo(nombre: "hy4-flash", id: "hy4-flash") == "Hy4 Flash")
        #expect(PresentacionEvento.nombreDeModelo(nombre: nil, id: "qwen2.5-0.5b-instruct") == "Qwen2.5 0.5B Instruct")
        #expect(PresentacionEvento.nombreDeModelo(nombre: "  ", id: "inkling-2-mini") == "Inkling 2 Mini")
    }

    @Test("Inventario: nombre sin extensión, con formato aparte y sin hash de commit")
    func nombreInventario() {
        let gguf = PresentacionEvento.nombreInventario("ternary-bonsai-2.5-27b.gguf")
        #expect(gguf.nombre == "Ternary Bonsai 2.5 27B")
        #expect(gguf.insignias == ["GGUF"])

        let conHash = PresentacionEvento.nombreInventario("haru-mlx-7fe6b76")
        #expect(conHash.nombre == "Haru")
        #expect(conHash.insignias == ["MLX"])

        let sinFormato = PresentacionEvento.nombreInventario("Hy4 Flash")
        #expect(sinFormato.nombre == "Hy4 Flash")
        #expect(sinFormato.insignias.isEmpty)
    }


    // MARK: - Revisión 2: detalle, procedencia, motores, caché y hashes

    @Test("Aviso de caché: modelo y motor con su nombre de presentación, nunca ids crudos")
    func avisoCacheFormateado() {
        let aviso = AvisoCache(id: "c1", modelo: "ternary-bonsai-2.5-27b", motor: "llamacpp",
                               version: "b12777", versionAnterior: "b12700", espera: 8.4, esperaAnterior: 5.1, cache: 0.3, cacheAnterior: 0.97)
        #expect(aviso.titular == "Ternary Bonsai 2.5 27B tarda más en empezar a contestar: 8,4 s de media, antes 5,1 s")
        #expect(aviso.resumen.contains("llama.cpp") && !aviso.resumen.contains("llamacpp"))
    }

    @Test("Motores sin nombre propio en el catálogo se presentan con su nombre")
    func nombresMotoresRestantes() {
        #expect(PresentacionEvento.motorPresentado("egemma") == "EmbeddingGemma")
        #expect(PresentacionEvento.motorPresentado("haru-mlx") == "Haru")
        #expect(PresentacionEvento.motorPresentado("idol-sdk") == "Idol")
        #expect(PresentacionEvento.motorPresentado("acestep") == "ACE-Step")
        #expect(PresentacionEvento.motorPresentado("atomic") == "Atomic Engine")
        #expect(PresentacionEvento.motorPresentado("llamacpp-prism") == "llama.cpp (PrismML)")
    }

    @Test("Instalación de motor: el detalle que repite motor y versión se omite")
    func instalacionRedundante() {
        let redundante = objeto(tipo: "instalacion_motor", "llamacpp b12777")
        var repetido = redundante
        repetido = EntradaHistorialOperaciones(id: "x", tipo: "instalacion_motor", titulo: "Instalación de motor",
                                               objeto: "llamacpp b12777", resultado: "completado", fuente: "trabajo",
                                               detalle: "llamacpp instalado en la versión b12777")
        #expect(PresentacionEvento.detalleRedundante(repetido))
        let informativo = EntradaHistorialOperaciones(id: "y", tipo: "instalacion_motor", titulo: "Instalación de motor",
                                                      objeto: "haru-mlx c-7fe6b76", resultado: "completado", fuente: "trabajo",
                                                      detalle: "haru_mlx importa con MLX en Device(gpu, 0); sin modelo")
        #expect(!PresentacionEvento.detalleRedundante(informativo))
        #expect(!PresentacionEvento.detalleRedundante(redundante))
    }

    @Test("Generación sin campos estructurados: el modelo del detalle se presenta, no se deja en minúscula")
    func detalleGeneracionSinEstructura() {
        #expect(PresentacionEvento.detalleGeneracionTexto("mflux, flux, 3 salidas", nombres: [:])
                == "MFLUX, Flux, 3 salidas")
        #expect(PresentacionEvento.detalleGeneracionTexto("idol-sdk, idol-splat, 102.4 s, 3 salidas", nombres: [:])
                == "Idol, Idol Splat, 102.4 s, 3 salidas")
    }

    @Test("La procedencia omite el tipo cuando repite el titular")
    func procedenciaSinRepetirTitulo() {
        #expect(PresentacionEvento.procedencia(tipo: "descarga", titulo: "Descarga", fuente: "trabajo") == "trabajo")
        #expect(PresentacionEvento.procedencia(tipo: "generacion", titulo: "Generación text2vid", fuente: "trabajo")
                == "Generación · trabajo")
    }

    @Test("Un hash completo se abrevia a sus 8 primeros caracteres")
    func hashAbreviado() {
        let texto = "asset oficial llama-b12830-bin-macos-arm64.tar.gz sha256 9197a0fcfdd0709055dda34f1dc8269e2b8dbf0e49343ce5f36326a849ef7ccd (digest)"
        let abreviado = PresentacionEvento.abreviarHashes(texto)
        #expect(abreviado.contains("9197a0fc…"))
        #expect(!abreviado.contains("9197a0fcfdd0709055dda34f1dc8269e2b8dbf0e49343ce5f36326a849ef7ccd"))
        #expect(abreviado.contains("llama-b12830-bin-macos-arm64.tar.gz"))
    }

    // MARK: - Ayudas

    private func decodificar(_ entrada: String) throws -> EntradaHistorialOperaciones {
        let sobre = #"{"version_contrato":1,"capturado":null,"entradas":["# + entrada + #"],"fuentes":{},"truncado":false,"error":null}"#
        let respuesta = try JSONDecoder().decode(RespuestaHistorialOperaciones.self, from: Data(sobre.utf8))
        return try #require(respuesta.entradas.first)
    }

    private func generacion(detalle: DetalleGeneracionEstructurado) -> EntradaHistorialOperaciones {
        EntradaHistorialOperaciones(
            id: "trabajo:gen", tipo: "generacion", titulo: "Generación",
            resultado: "completado", fuente: "trabajo", detalleEstructurado: detalle)
    }

    private func objeto(tipo: String, _ objeto: String) -> EntradaHistorialOperaciones {
        EntradaHistorialOperaciones(
            id: "trabajo:obj", tipo: tipo, titulo: "T", objeto: objeto,
            resultado: "completado", fuente: "trabajo")
    }
}
