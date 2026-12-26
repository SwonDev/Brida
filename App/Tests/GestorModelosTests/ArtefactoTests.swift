//
//  ArtefactoTests — ficha de artefacto con procedencia y campos ausentes
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Ficha de artefacto", .estadoDePruebaPropio)
struct ArtefactoTests {
    private func hf(_ nombre: String) throws -> ItemCatalogo {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, nombre)
        return try #require(respuesta.items.first)
    }

    @Test("Identidad, modalidad traducida e IDs canónicos disponibles")
    func identidad() throws {
        let item = try hf("hf_ficha_qwen")
        let ficha = PresentacionArtefacto.desde(item, proveedor: .hf)
        #expect(ficha.proveedor == "Hugging Face")
        #expect(ficha.idRepositorio == item.id)
        #expect(ficha.revision == (item.revision ?? PresentacionArtefacto.noInformado))
        #expect(!ficha.modalidad.isEmpty && !ficha.modalidadCanonica.isEmpty)
        if item.tarea != nil {
            #expect(ficha.tarea != PresentacionArtefacto.noInformado)
            #expect(ficha.tareaCanonica == item.tarea)
        }
        #expect(ficha.etiquetaAccesibilidad.contains(ficha.modalidadCanonica))
        #expect(ficha.etiquetaAccesibilidad.contains(ficha.tareaCanonica))
        #expect(PresentacionArtefacto.modalidad("embeddings") == "Búsqueda por significado")
        #expect(PresentacionArtefacto.tarea("text-to-image") == "Texto a imagen")
        // Una tarea que Brida no conoce se enseña tal como la publica su autor.
        #expect(PresentacionArtefacto.tarea("tarea-inventada") == "tarea-inventada")
        #expect(PresentacionArtefacto.tarea(" ") == PresentacionArtefacto.noInformado)
    }

    @Test("Los campos ausentes se dicen No informado en su sitio, sin deducirlos")
    func camposAusentes() throws {
        var objeto = try Fixture.objeto("hf_ficha_qwen")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            Issue.record("Fixture sin items")
            return
        }
        items[0]["licencia_hf"] = NSNull()
        items[0]["revision"] = NSNull()
        items[0]["tarea"] = NSNull()
        items[0]["autor"] = NSNull()
        items[0]["cuantizaciones"] = []
        var archivos = (items[0]["archivos"] as? [[String: Any]]) ?? []
        if !archivos.isEmpty {
            archivos[0]["bytes"] = NSNull()
            archivos[0]["sha256"] = NSNull()
            archivos[0]["formato"] = NSNull()
            items[0]["archivos"] = archivos
        }
        objeto["items"] = items
        let item = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto)).items[0]
        let ficha = PresentacionArtefacto.desde(item, proveedor: .hf)
        #expect(ficha.licencia == PresentacionArtefacto.noInformado)
        #expect(ficha.fuenteLicencia == PresentacionArtefacto.noInformado)
        let licenciaVisible = PresentacionMetadatosFicha.licencia(
            ficha.licencia, fuente: ficha.fuenteLicencia, sinDato: PresentacionArtefacto.noInformado)
        #expect(licenciaVisible.texto == PresentacionArtefacto.noInformado)
        #expect(licenciaVisible.procedencia == nil)
        #expect(ficha.revision == PresentacionArtefacto.noInformado)
        #expect(ficha.propietario == PresentacionArtefacto.noInformado)
        #expect(ficha.tarea == PresentacionArtefacto.noInformado)
        #expect(ficha.archivos.allSatisfy { $0.cuantizacion == PresentacionArtefacto.noInformado })
        if let primero = ficha.archivos.first {
            #expect(primero.hash == PresentacionArtefacto.noInformado)
            #expect(primero.hashCompleto == nil)
        }
    }

    @Test("Compatibilidad: salida del backend, nunca deducida del nombre")
    func compatibilidad() throws {
        var objeto = try Fixture.objeto("hf_ficha_qwen")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else { return }
        items[0]["cabe_ahora"] = NSNull()
        items[0]["compatibilidad_motivo"] = NSNull()
        objeto["items"] = items
        var item = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto)).items[0]
        #expect(PresentacionArtefacto.desde(item, proveedor: .hf).compatibilidad == "Sin confirmar")

        items[0]["cabe_ahora"] = false
        items[0]["compatibilidad_motivo"] = "no cabe con el contexto pedido"
        objeto["items"] = items
        item = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto)).items[0]
        let incompatible = PresentacionArtefacto.desde(item, proveedor: .hf)
        #expect(incompatible.compatibilidad == "Incompatible")
        #expect(incompatible.causaCompatibilidad == "no cabe con el contexto pedido")
    }

    @Test("La causa de compatibilidad no repite el motivo de encaje")
    func causaCompatibilidadVisible() throws {
        var objeto = try Fixture.objeto("hf_ficha_qwen")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            Issue.record("Fixture sin items")
            return
        }
        let motivo = "No cabe con el contexto elegido"
        items[0]["cabe_ahora"] = false
        items[0]["compatibilidad_motivo"] = motivo
        objeto["items"] = items
        let item = try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(objeto)).items[0]
        let ficha = PresentacionArtefacto.desde(item, proveedor: .hf)

        #expect(ficha.compatibilidad == "Incompatible")
        #expect(ficha.causaCompatibilidadVisible(motivoEncaje: motivo) == nil)
        #expect(ficha.causaCompatibilidadVisible(motivoEncaje: "Otro motivo") == motivo)
    }

    @Test("Los estados diferencian ausencia, gated, error y caché sin conexión")
    func estados() {
        let sinDato = PresentacionArtefacto.estado(fase: .listo, archivos: 0,
                                                   sinConexion: false, cacheFecha: nil)
        #expect(sinDato.titulo == "Sin ficheros publicados")
        #expect(sinDato.accion == nil)
        let cargando = PresentacionArtefacto.estado(fase: .cargando, archivos: 0,
                                                    sinConexion: false, cacheFecha: nil)
        #expect(cargando.titulo == "Leyendo la ficha")
        let gated = PresentacionArtefacto.estado(fase: .requiereCuenta, archivos: 0,
                                                 mensaje: "Acceso restringido",
                                                 sinConexion: false, cacheFecha: nil)
        #expect(gated.titulo == "Se necesita acceso")
        #expect(gated.causa == "Acceso restringido")
        let error = PresentacionArtefacto.estado(fase: .error,
                                                 archivos: 0, sinConexion: false, cacheFecha: nil)
        #expect(error.accion == "Reintentar")
        let sinRed = PresentacionArtefacto.estado(fase: .listo, archivos: 2,
                                                  sinConexion: true, cacheFecha: "2026-11-27 13:28:39")
        #expect(sinRed.titulo == "Sin conexión")
        #expect(sinRed.causa.contains("27/11/26"))
    }
}
