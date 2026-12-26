//
//  EstadosDescargaTests.swift — un único mapa de estado, barra y tamaño en la cola
//
//  Nada de «Completada» con barra a medias, ni «0 GiB de 0 GiB», ni barra sin tamaño.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Estados coherentes de Descargas", .estadoDePruebaPropio)
struct EstadosDescargaTests {
    private func descarga(estado: String, total: Int?, hechos: Int?) throws -> Descarga {
        func n(_ v: Int?) -> String { v.map(String.init) ?? "null" }
        let json = """
        {"id":"t1","entrada":null,"resumen":"Modelo","estado":"\(estado)","mensaje":null,
         "bytes_total":\(n(total)),"bytes_hechos":\(n(hechos)),"creado":null,"actualizado":null,
         "ident":null,"archivos":[]}
        """
        return try JSONDecoder().decode(Descarga.self, from: Data(json.utf8))
    }

    @Test("Completada: barra al 100 % con el tamaño real, aunque los bytes hechos vayan atrasados")
    func completada() throws {
        let p = PresentacionDescargas.progreso(try descarga(estado: "hecho", total: 20_971_520, hechos: 8_000_000), locale: Locale(identifier: "es"))
        #expect(p.etiqueta == "Completada")
        #expect(p.fraccion == 1)
        #expect(p.tamano == "21 MB")
    }

    @Test("Completada sin tamaño: sin barra y «Tamaño no informado», nunca 0 de 0")
    func completadaSinTamano() throws {
        for total in [nil, 0] {
            let p = PresentacionDescargas.progreso(try descarga(estado: "completado", total: total, hechos: 0))
            #expect(p.fraccion == nil)
            #expect(p.tamano == "Tamaño sin confirmar")
            #expect(!p.tamano.contains("0 GB"))
        }
    }

    @Test("El tiempo restante no depende de velocidad ni bytes atrasados en una descarga completada")
    func restanteCompletada() throws {
        let completa = try descarga(estado: "hecho", total: 100, hechos: 40)
        #expect(PresentacionDescargas.restante(completa, velocidad: nil) == "–")

        let yaTransferida = try descarga(estado: "descargando", total: 100, hechos: 100)
        #expect(PresentacionDescargas.restante(yaTransferida, velocidad: nil) == "–")
    }

    @Test("El tiempo restante usa bytes agregados de archivos cuando falta el total de la cola")
    func restantePorArchivos() {
        let archivo = ArchivoDescarga(nombre: "modelo.gguf", bytesTotal: 100, bytesHechos: 20,
                                      sha256Esperado: nil, sha256Verificado: false)
        let descarga = Descarga(id: "t2", resumen: "Modelo", estado: "descargando",
                                archivos: [archivo])
        #expect(PresentacionDescargas.restante(descarga, velocidad: 20) == "4 s")
        #expect(PresentacionDescargas.restante(descarga, velocidad: .infinity) == "Sin dato")
    }

    @Test("Con una velocidad casi nula no hay plazo que decir, y no se cierra la app")
    func plazoSinSentido() throws {
        let casiParada = try descarga(estado: "descargando", total: 30_000_000_000, hechos: 100)
        for velocidad in [1e-30, .leastNonzeroMagnitude, 1] {
            #expect(PresentacionDescargas.restante(casiParada, velocidad: velocidad) == "Sin dato", "\(velocidad) B/s")
        }
        for (plazo, dicho) in [(99 * 3600.0, true), (99 * 3600 + 1, false), (0.2, true), (-1, false), (.nan, false), (.infinity, false)] {
            #expect((PresentacionDescargas.tiempo(segundos: plazo) != nil) == dicho, "\(plazo) s")
        }
    }

    @Test("Ningún otro tiempo de la app se convierte sin comprobar que se puede decir",
          arguments: [1e30, Double.greatestFiniteMagnitude, .infinity, .nan])
    func otrosTiempos(segundos: Double) {
        #expect(PlanEstudio.textoTiempo(segundos) == nil)
        #expect(!AlmacenGaleria.textoDuracion(segundos).contains(":"))
        #expect(!PresentacionResultadoArtefacto.textoDuracion(segundos).isEmpty)
        #expect(VideoMuestraCivitai.formato(segundos) == "–")
        #expect(CambioAlmacenamientoHoja.tiempo(segundos) == "Sin dato")
        let prueba = CasoPruebaPesada(id: "p", nombre: "p", origen: .planFijo, clase: nil, estado: .medido, estadoBruto: "medido",
                                      hora: nil, horaDesdeHistorial: false, intentos: 1, duracionS: segundos, picoWiredGiB: nil,
                                      jobId: nil, resumen: nil, motivo: nil)
        #expect(prueba.duracionTexto == nil)
    }

    @Test("Completada: sin velocidad se dice «–», no «Sin dato»")
    func velocidadCompletada() throws {
        let completa = try descarga(estado: "hecho", total: 100, hechos: 100)
        let activa = try descarga(estado: "descargando", total: 100, hechos: 40)
        #expect(PresentacionDescargas.velocidad(
            nil, completada: PresentacionDescargas.esCompletada(completa.estado)) == "–")
        #expect(PresentacionDescargas.velocidad(
            nil, completada: PresentacionDescargas.esCompletada(activa.estado)) == "Sin dato")
        #expect(PresentacionDescargas.velocidad(2_097_152).hasSuffix("MB/s"))
    }

    @Test("Cancelada se nombra como estado y solo dibuja barra si hubo avance")
    func cancelada() throws {
        let sinAvance = PresentacionDescargas.progreso(try descarga(estado: "cancelado", total: 1_073_741_824, hechos: 0))
        #expect(sinAvance.etiqueta == "Cancelada")
        #expect(sinAvance.fraccion == nil)
        let conAvance = PresentacionDescargas.progreso(try descarga(estado: "cancelado", total: 1_073_741_824, hechos: 536_870_912), locale: Locale(identifier: "es"))
        #expect(conAvance.fraccion == 0.5)
        #expect(conAvance.tamano == "536,9 MB de 1,1 GB")
    }

    @Test("Descargando muestra la barra real; en espera no dibuja una barra vacía")
    func activaYEspera() throws {
        let activa = PresentacionDescargas.progreso(try descarga(estado: "descargando", total: 1000, hechos: 250))
        #expect(activa.fraccion == 0.25)
        let espera = PresentacionDescargas.progreso(try descarga(estado: "en cola", total: 1000, hechos: 0))
        #expect(espera.etiqueta == "En espera")
        #expect(espera.fraccion == nil)
        let pausada = PresentacionDescargas.progreso(try descarga(estado: "pausada", total: 1000, hechos: 450))
        #expect(pausada.fraccion == 0.45, "la pausa conserva por dónde iba")
    }

    @Test("Los bytes hechos nunca superan el total ni dan fracciones fuera de rango")
    func acotado() throws {
        let p = PresentacionDescargas.progreso(try descarga(estado: "descargando", total: 1000, hechos: 5000))
        #expect(p.fraccion == 1)
    }

    @Test("Frescura en lenguaje de usuario, sin nombres de archivo")
    func frescura() {
        let ahora = Date()
        let marca = MarcaFrescura(capturado: ahora.addingTimeInterval(-37_380), fuente: "caché recomendaciones.json", tipo: .archivoGuardado)
        #expect(marca.resumen(ahora: ahora) == "Actualizado hace 10 h")
        #expect(!marca.resumen(ahora: ahora).contains("json"))
        #expect(!marca.frasePendiente(ahora: ahora).contains("json"))
        #expect(MarcaFrescura.antiguedad(ahora.addingTimeInterval(-300), ahora: ahora) == "hace 5 min")
        #expect(MarcaFrescura.antiguedad(ahora.addingTimeInterval(-3 * 86_400), ahora: ahora) == "hace 3 días")
    }

    @Test("la pausa se nombra con tono neutro, nunca el verde del éxito")
    func pausaTonoNeutro() {
        #expect(PresentacionDescargas.tono("pausada") == .pausa)
        #expect(PresentacionDescargas.tono("hecho") == .activo)
        #expect(PresentacionDescargas.tono("en_cola") == .desconocido)
    }

    @Test("Activa, pausa, éxito y fallo tienen tonos diferenciados")
    func tonosDiferenciados() {
        let tonos = ["descargando", "pausada", "hecho", "fallo"].map(PresentacionDescargas.tono)
        #expect(Set(tonos).count == tonos.count)
    }
}

@Suite("Textos en lenguaje de usuario", .estadoDePruebaPropio)
struct TextosUsuarioTests {
    private func evento(_ id: String, _ resumen: String, tipo: String = "motor") throws -> EventoActividad {
        let json = """
        {"id":"\(id)","fecha":"2026-11-24T10:54:55+00:00","fuente":"estado.json","severidad":"info",
         "tipo":"\(tipo)","resumen":"\(resumen)","detalle_redactado":null}
        """
        return try JSONDecoder().decode(EventoActividad.self, from: Data(json.utf8))
    }

    @Test("Los titulares de motor llevan el motor delante y el bloqueo se explica")
    func titularesDeMotor() {
        #expect(PresentacionEvento.resumen("al día", tipo: "motor", id: "motor-mtplx") == "MTPLX al día")
        let bloqueo = PresentacionEvento.resumen("bloqueado: abierto (pánico del kernel en M5 Max)", tipo: "motor", id: "motor-splash")
        #expect(bloqueo == "Splash bloqueado por el fabricante (pánico del kernel en M5 Max)")
        #expect(!bloqueo.contains(": abierto"))
    }

    @Test("Las entradas consecutivas iguales se agrupan")
    func agrupa() throws {
        let eventos = [try evento("motor-omlx", "al día"), try evento("motor-omlx", "al día"),
                       try evento("motor-strata", "al día")]
        let grupos = PresentacionEvento.agrupar(eventos)
        #expect(grupos.map(\.veces) == [2, 1])
    }

    @Test("DiscoTrabajo agrupa por tipo y no muestra archivos sueltos")
    func usosAgrupados() throws {
        let nombres = ["server.py", "config.py", "com.ejemplo.dictado.plist", "SKILL.md"]
        let lista = try nombres.map { nombre in
            try JSONDecoder().decode(ConsumidorAlmacenamiento.self,
                                     from: Data(#"{"modelo":null,"motor":null,"campo":null,"consumidor":"/x/\#(nombre)"}"#.utf8))
        }
        let usos = VistaAlmacenamiento.usos(lista)
        let resumen = try #require(usos.resumen)
        for nombre in nombres { #expect(!resumen.contains(nombre)) }
        #expect(resumen.contains("2 scripts"))
        #expect(resumen.contains("1 servicio"))
        #expect(usos.completo?.contains("server.py") == true)
    }

    @Test("Los descartes de Recomendados dicen qué falta, sin fórmula ni decimales con punto")
    func descartes() throws {
        var cache = try Fixture.objeto("recomendaciones_exito")
        let motivo = "no cabe ni con 32768 tokens: 421,8 GB + wired base 4,3 > techo 104 GB"
        cache["descartes"] = ["org/grande": motivo, "org/otro": "no es de chat"]
        cache["descartes_memoria"] = ["org/grande": ["contexto": 32_768, "necesita_gib": 421.8, "tope_gib": 104]]
        let nueva = try JSONDecoder().decode(CacheRecomendaciones.self, from: Fixture.datos(cache))
        let falta = try #require(nueva.descartesMemoria?["org/grande"])
        #expect(VistaRecomendados.descarteLegible(motivo, falta: falta) == "Necesita 421,8 GB con 32K de contexto y aquí caben 104 GB")
        #expect(nueva.descartesMemoria?["org/otro"] == nil)

        // Una caché anterior no trae las cifras: ni se leen del texto ni sale la fórmula.
        cache["descartes_memoria"] = nil
        let antigua = try JSONDecoder().decode(CacheRecomendaciones.self, from: Fixture.datos(cache))
        #expect(antigua.descartesMemoria == nil)
        for texto in [motivo, "no cabe ni con 32768 tokens: 421.8 GiB + wired base 4.3 > techo 104.0 GiB"] {   // unidad-literal
            #expect(VistaRecomendados.descarteLegible(texto, falta: nil) == "No cabe en este Mac")
        }
        #expect(VistaRecomendados.descarteLegible("no es de chat", falta: nil) == "no es de chat")
    }
}
