import Foundation
import Testing
@testable import BarraBrida
@testable import GestorModelosCore

@Suite("La barra de menús en cada idioma", .estadoDePruebaPropio)
struct IdiomasBarraTests {
    private func enIdioma<R>(_ seleccion: SeleccionIdiomaApp, _ cuerpo: () throws -> R) rethrows -> R {
        let registro = RegistroIdiomaActivo()
        registro.poner(seleccion)
        return try RegistroIdiomaActivo.$compartido.withValue(registro, operation: cuerpo)
    }

    @Test("El resumen de un aviso se corta y termina con la puntuación de su idioma")
    func resumenDeAviso() {
        for (idioma, texto, resumen) in [
            (SeleccionIdiomaApp.espanol, "«Vídeo (int8)» no se completó (sin memoria); no se reintenta solo.", "«Vídeo» no se completó."),
            (.ingles, "“Video (int8)” wasn’t completed (no memory); it isn’t retried automatically.", "“Video” wasn’t completed."),
            (.chinoSimplificado, "“视频（int8）”未完成（内存不足）；不会自动重试。", "“视频”未完成。"),
            (.chinoSimplificado, "数据磁盘没有响应。", "数据磁盘没有响应。"),
        ] {
            #expect(enIdioma(idioma) { FormatoBarra.resumenAviso(texto) } == resumen)
        }
    }

    @Test("Quitar un modelo de memoria no se confunde con bajarlo de Internet")
    func descargarDeMemoria() {
        let accion = AccionBarra.descargarModelo("qwen4-35b")
        #expect(enIdioma(.espanol) { accion.titulo } == "Quitar Qwen4 35B de la memoria")
        #expect(enIdioma(.ingles) { accion.titulo }.hasPrefix("Unload "))
        #expect(enIdioma(.chinoSimplificado) { accion.titulo }.contains("移出内存"))
        let bajar = AccionBarra.descargarYAlta("equipo/Modelo-7B-GGUF")
        #expect(enIdioma(.ingles) { bajar.titulo } == "Download Modelo 7B", "lo que se está haciendo se lee en el panel")
        #expect(enIdioma(.espanol) { AccionBarra.razonamiento(ident: "m", nivel: "high").titulo } == "Cambiar el razonamiento a Alto")
        #expect(enIdioma(.espanol) { AccionBarra.contexto(ident: "m", tokens: 262_144).titulo } == "Cambiar el contexto a 256K")
    }

    @Test("Los tiempos y los estados siguen el idioma")
    func tiemposYEstados() {
        let ahora = Date(timeIntervalSince1970: 1_800_000_000)
        let antes = ahora.addingTimeInterval(-720)
        #expect(enIdioma(.espanol) { FormatoBarra.horaRelativa(antes, ahora: ahora) } == "hace 12 min")
        #expect(enIdioma(.ingles) { FormatoBarra.horaRelativa(antes, ahora: ahora) } == "12 min ago")
        #expect(enIdioma(.chinoSimplificado) { FormatoBarra.horaRelativa(antes, ahora: ahora) } == "12 分钟前")
        #expect(enIdioma(.ingles) { TonoEstadoBarra.error.textoAccesible } == "there is an error to review")
    }

    @Test("Lo que el servicio guardó en español se lee en el idioma de la persona, sin perder ningún dato")
    func estadosGuardados() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let rutas = prueba.rutas
        try Data("""
        [{"id": "1", "estado": "fallo", "mensaje": "la descarga falló", "entrada": {"repo": "equipo/modelo", "archivo": "pesos.gguf"}}]
        """.utf8).write(to: rutas.estado("descargas.json"))
        try Data("""
        {"avisos": {"a": {"texto": "El disco de datos no responde", "severidad": "error", "desde": 1}}}
        """.utf8).write(to: rutas.estado("vigilante.json"))

        for (idioma, mensaje, aviso) in [
            (SeleccionIdiomaApp.espanol, "la descarga falló", "El disco de datos no responde"),
            (.ingles, "the download failed", "The data disk doesn’t respond"),
            (.chinoSimplificado, "下载失败", "数据磁盘没有响应"),
        ] {
            let descarga = try #require(enIdioma(idioma) { ArchivosBarra.descargas(rutas) }.first)
            #expect(descarga.mensaje == mensaje)
            #expect(descarga.archivo == "pesos.gguf")
            let avisos = enIdioma(idioma) { ArchivosBarra.vigilante(rutas, procesos: ProcesosSistemaBarra()).avisos }
            #expect(avisos.first?.texto == aviso)
        }
    }
}
