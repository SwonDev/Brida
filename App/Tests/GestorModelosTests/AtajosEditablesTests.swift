//
//  AtajosEditablesTests.swift — atajos reasignables: conflictos, persistencia, copia y menú
//
//  Ninguna prueba toca el dominio estándar: cada una usa unas preferencias en
//  memoria (`DefaultsDePrueba.nuevo()`) que desaparecen con la prueba.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

private func estadoAtajos() -> EstadoMenuBrida {
    EstadoMenuBrida(columnas: .all, tema: .brida, modoVista: .rejilla,
                    hayModelos: true, motivoActuarSobreModelos: nil, hayFichaAbierta: false)
}

/// Preferencias en memoria propias de una prueba: no dejan residuos.
private struct SuiteAislada {
    let defaults = DefaultsDePrueba.nuevo()
}

// MARK: - Modelo puro

@Suite("Combinaciones y conflictos", .estadoDePruebaPropio)
struct AtajosConflictosTests {

    @Test("La combinación de fábrica se escribe como el catálogo de la Ayuda")
    func formatoVisible() {
        #expect(CombinacionAtajo("o", comando: true, mayusculas: true).visible == "⌘⇧O")
        #expect(CombinacionAtajo("?", comando: true, mayusculas: true).visible == "⌘⇧?")
        #expect(CombinacionAtajo("0", comando: true).visible == "⌘0")
        #expect(CombinacionAtajo("k", comando: true, control: true).visible == "⌘⌃K")
    }

    @Test("Sin ⌘ no se puede asignar: robaría texto; las teclas de control o de función no son caracteres")
    func exigeComando() {
        #expect(!CombinacionAtajo("a").valida(en: .aplicacion))
        #expect(!CombinacionAtajo("a", mayusculas: true).valida(en: .aplicacion))
        #expect(!CombinacionAtajo("a", opcion: true).valida(en: .aplicacion))
        #expect(!CombinacionAtajo("a", control: true).valida(en: .aplicacion), "⌃A es edición de línea")
        #expect(!CombinacionAtajo("2", opcion: true).valida(en: .aplicacion), "⌥2 escribe @ en teclado ISO")
        #expect(CombinacionAtajo("a", comando: true).valida(en: .aplicacion))
        #expect(CombinacionAtajo("?", comando: true, mayusculas: true).valida(en: .aplicacion))
        #expect(!CombinacionAtajo("", comando: true).valida(en: .aplicacion))
        #expect(!CombinacionAtajo(" ", comando: true).valida(en: .aplicacion))
        #expect(!CombinacionAtajo("\u{F702}", comando: true).valida(en: .aplicacion), "flecha izquierda")
        #expect(!CombinacionAtajo("\u{7F}", comando: true).valida(en: .aplicacion), "DEL")
        #expect(!CombinacionAtajo("\u{1B}", comando: true).valida(en: .aplicacion), "Esc")
    }

    @Test("Los valores de fábrica no chocan entre sí ni con los reservados")
    func fabricaSinConflictos() {
        let completo = CatalogoAtajos.completar([:])
        for comando in CatalogoAtajos.editables {
            let combinacion = CatalogoAtajos.combinacion(de: comando.id, asignaciones: [:])
            #expect(combinacion == comando.defecto)
            #expect(CatalogoAtajos.conflictos(para: comando.id, comando.defecto, asignaciones: completo).isEmpty,
                    "El valor de fábrica de \(comando.id) choca")
        }
    }

    @Test("Asignar a un comando la combinación de otro se detecta y se explica")
    func conflictoEntreComandosBrida() {
        let nueva = CombinacionAtajo("0", comando: true)
        let conflictos = CatalogoAtajos.conflictos(para: "ver.buscar", nueva, asignaciones: [:])
        #expect(conflictos.contains { $0.comandoId == "ver.alternar-navegacion" })
        #expect(conflictos.contains { $0.explicacion.contains("Mostrar u ocultar la navegación") })
    }

    @Test("Un atajo de macOS o de otra parte de la app se detecta como reservado")
    func conflictoConReservados() {
        let sistema = CatalogoAtajos.conflictos(para: "ver.buscar", CombinacionAtajo("q", comando: true),
                                                asignaciones: [:])
        #expect(sistema.contains { $0.comandoId == nil && $0.explicacion.contains("macOS") })

        let propia = CatalogoAtajos.conflictos(para: "ver.buscar", CombinacionAtajo("2", comando: true, opcion: true),
                                               asignaciones: [:])
        #expect(propia.contains { $0.comandoId == nil && $0.explicacion.contains("Brida") })
    }

    @Test("Reasignar un comando a su propia combinación no es un conflicto")
    func mismoComandoNoChoca() {
        let propia = CombinacionAtajo("k", comando: true)
        #expect(CatalogoAtajos.conflictos(para: "ver.buscar", propia, asignaciones: [:]).isEmpty)
    }

    @Test("Un comando quitado («Sin atajo») libera su combinación")
    func quitarLiberaCombinacion() {
        let asignaciones = ["ver.alternar-navegacion": AsignacionAtajo(nil)]
        let conflictos = CatalogoAtajos.conflictos(para: "ver.buscar", CombinacionAtajo("0", comando: true),
                                                   asignaciones: asignaciones)
        #expect(conflictos.isEmpty)
    }
}

// MARK: - Persistencia y restauración

@Suite("Persistencia de atajos", .estadoDePruebaPropio)
@MainActor
struct AlmacenAtajosTests {

    @Test("Una asignación sobrevive a reiniciar el almacén")
    func persisteEntreArranques() {
        let suite = SuiteAislada()
        let primero = AlmacenAtajos(defaults: suite.defaults)
        let nueva = CombinacionAtajo("j", comando: true)
        #expect(primero.asignar(nueva, a: "ver.buscar").isEmpty)

        let despues = AlmacenAtajos(defaults: suite.defaults)
        #expect(despues.combinacion(de: "ver.buscar") == nueva)
        #expect(despues.texto(de: "ver.buscar") == "⌘J")
    }

    @Test("Un conflicto no guarda nada y devuelve la explicación")
    func conflictoNoGuarda() {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        let encontrados = almacen.asignar(CombinacionAtajo("0", comando: true), a: "ver.buscar")
        #expect(!encontrados.isEmpty)
        #expect(almacen.asignaciones.isEmpty)
        #expect(almacen.combinacion(de: "ver.buscar") == CombinacionAtajo("k", comando: true))
    }

    @Test("Restablecer un comando vuelve a su valor de fábrica")
    func restableceUno() {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        almacen.asignar(CombinacionAtajo("j", comando: true), a: "ver.buscar")
        almacen.restablecer("ver.buscar")
        #expect(almacen.combinacion(de: "ver.buscar") == CombinacionAtajo("k", comando: true))
        #expect(almacen.asignaciones.isEmpty)
    }

    @Test("Restaurar todo borra la configuración y el dato guardado")
    func restableceTodos() {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        almacen.asignar(nil, a: "ver.alternar-navegacion")
        almacen.asignar(CombinacionAtajo("j", comando: true), a: "ver.buscar")
        almacen.restablecerTodos()
        #expect(almacen.asignaciones.isEmpty)
        #expect(suite.defaults.data(forKey: AlmacenAtajos.clave) == nil)
        #expect(almacen.texto(de: "ver.alternar-navegacion") == "⌘0")
    }

    @Test("Quitar un atajo se muestra como «Sin atajo» y se guarda")
    func quitarAtajo() {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        almacen.asignar(nil, a: "ver.buscar")
        #expect(almacen.texto(de: "ver.buscar") == "Sin atajo")
        #expect(AlmacenAtajos(defaults: suite.defaults).texto(de: "ver.buscar") == "Sin atajo")
    }

    @Test("Un id que no es reasignable no se guarda")
    func soloComandosEditables() {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        almacen.asignar(CombinacionAtajo("j", comando: true), a: "id.inexistente")
        #expect(almacen.asignaciones.isEmpty)
    }
}

// MARK: - Exportar e importar

@Suite("Copia de atajos", .estadoDePruebaPropio)
@MainActor
struct CopiaAtajosTests {

    @Test("Exportar e importar devuelve la misma configuración")
    func idaYVuelta() throws {
        let origen = SuiteAislada()
        let destino = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: origen.defaults)
        almacen.asignar(CombinacionAtajo("j", comando: true, opcion: true), a: "ver.buscar")
        almacen.asignar(nil, a: "ver.alternar-navegacion")

        let datos = try almacen.exportar()
        let importado = AlmacenAtajos(defaults: destino.defaults)
        let resultado = try importado.importar(datos)

        #expect(resultado.ignorados.isEmpty)
        #expect(importado.asignaciones == almacen.asignaciones)
        #expect(importado.texto(de: "ver.alternar-navegacion") == "Sin atajo")
    }

    @Test("Un id desconocido se omite y se informa, sin rechazar el archivo")
    func ignoraIdsDesconocidos() throws {
        let texto = """
        {"version":1,"asignaciones":{"comando.que.ya.no.existe":{},"ver.buscar":{"combinacion":{"tecla":"j","comando":true,"control":false,"opcion":false,"mayusculas":false}}}}
        """
        let resultado = try CopiaAtajos.analizar(Data(texto.utf8))
        #expect(resultado.ignorados == ["comando.que.ya.no.existe"])
        #expect(resultado.asignaciones["ver.buscar"]?.combinacion == CombinacionAtajo("j", comando: true))
    }

    @Test("Un archivo con conflictos se rechaza entero y no cambia nada")
    func rechazaConflictos() throws {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        almacen.asignar(CombinacionAtajo("j", comando: true), a: "ver.buscar")
        let conflictivo = """
        {"version":1,"asignaciones":{"ver.buscar":{"combinacion":{"tecla":"0","comando":true,"control":false,"opcion":false,"mayusculas":false}}}}
        """
        do {
            _ = try almacen.importar(Data(conflictivo.utf8))
            Issue.record("Debió rechazar el archivo con conflictos")
        } catch let error as ErrorCopiaAtajos {
            guard case .conflictos(let ids) = error else {
                Issue.record("Error inesperado: \(error)")
                return
            }
            #expect(ids.contains("ver.buscar"))
        } catch {
            Issue.record("Error inesperado: \(error)")
        }
        #expect(almacen.combinacion(de: "ver.buscar") == CombinacionAtajo("j", comando: true))
    }

    @Test("Rechaza un archivo demasiado grande, mal formado, de otra versión o con una tecla sin modificador")
    func rechazaArchivosInvalidos() {
        #expect(throws: ErrorCopiaAtajos.tamano) {
            _ = try CopiaAtajos.analizar(Data(repeating: 0x20, count: CopiaAtajos.tamanoMaximo + 1))
        }
        #expect(throws: ErrorCopiaAtajos.formato) {
            _ = try CopiaAtajos.analizar(Data("no es json".utf8))
        }
        #expect(throws: ErrorCopiaAtajos.version) {
            _ = try CopiaAtajos.analizar(Data(#"{"version":2,"asignaciones":{}}"#.utf8))
        }
        let sinModificador = #"{"version":1,"asignaciones":{"ver.buscar":{"combinacion":{"tecla":"k","comando":false,"control":false,"opcion":false,"mayusculas":false}}}}"#
        #expect(throws: ErrorCopiaAtajos.formato) {
            _ = try CopiaAtajos.analizar(Data(sinModificador.utf8))
        }
    }
}

// MARK: - Menú y hoja de Ayuda

@Suite("Menú y Ayuda con atajos reasignados", .estadoDePruebaPropio)
struct AtajosEnMenuTests {

    @Test("Un atajo reasignado llega al menú con su tecla y su texto")
    func menuAplicaReasignacion() {
        let asignaciones = ["ver.buscar": AsignacionAtajo(CombinacionAtajo("j", comando: true))]
        let buscar = items(estado: estadoAtajos(), asignaciones: asignaciones).first { $0.id == "ver.buscar" }
        #expect(buscar?.atajo == "⌘J")
        #expect(buscar?.claveAtajo != nil)
    }

    @Test("Un atajo quitado deja el elemento sin tecla, igual que uno sin atajo")
    func menuSinAtajo() {
        let asignaciones = ["ver.buscar": AsignacionAtajo(nil)]
        let buscar = items(estado: estadoAtajos(), asignaciones: asignaciones).first { $0.id == "ver.buscar" }
        #expect(buscar?.atajo == nil)
        #expect(buscar?.claveAtajo == nil)
    }

    @Test("Sin asignaciones, el menú conserva los atajos de fábrica")
    func fabricaSinCambios() {
        let menu = items(estado: estadoAtajos())
        for seccion in Seccion.todas where seccion.numeroAtajo != nil {
            let item = menu.first { $0.id == "ver.seccion.\(seccion.id)" }
            #expect(item?.atajo == "⌘\(seccion.numero)")
        }
        #expect(menu.first { $0.id == "ver.alternar-navegacion" }?.atajo == "⌘0")
    }

    @Test("La Ayuda muestra la combinación vigente del comando")
    func ayudaRefleja() {
        let asignaciones = ["ver.buscar": AsignacionAtajo(CombinacionAtajo("j", comando: true))]
        let fila = AtajosBrida.lista(asignaciones).first { $0.comando == "ver.buscar" }
        #expect(fila?.atajo == "⌘J")
        #expect(AtajosBrida.todos.first { $0.comando == "ver.buscar" }?.atajo == "⌘K")
    }

    @Test("Los comandos sin reasignar conservan su atajo aunque haya otras reasignaciones")
    func fijosNoCambian() {
        let asignaciones = ["ver.buscar": AsignacionAtajo(CombinacionAtajo("j", comando: true))]
        let lista = AtajosBrida.lista(asignaciones)
        #expect(lista.first { $0.id == "app.ajustes" }?.atajo == "⌘,")
        #expect(lista.first { $0.id == "ventana.minimizar" }?.atajo == "⌘M")
    }
}

// MARK: - Compatibilidad de la copia de seguridad

@Suite("Copia de seguridad con atajos", .estadoDePruebaPropio)
struct RespaldoAtajosTests {

    private func integridadValida(_ documento: DocumentoBrida) -> Bool {
        if case .success = ExportadorBrida.verificarIntegridad(documento) { return true }
        return false
    }

    private func documento(atajos: [String: AsignacionAtajo]?) throws -> DocumentoBrida {
        try ExportadorBrida.construirDocumentoCompleto(
            generado: "2026-11-30T12:00:00Z",
            preferencias: PreferenciasExportadas(),
            ajustesExtendidos: AjustesExtendidosExportados(atajosPersonalizados: atajos),
            manifiesto: [],
            favoritos: EstadoFavoritos.vacio,
            conversaciones: [],
            coleccionesX: [],
            perfilesInferencia: [],
            recetasModelos: [],
            cuentasReferencia: []
        )
    }

    @Test("Una copia v2 sin atajos sigue verificando y sin el campo nuevo en el JSON")
    func copiaAntiguaVerifica() throws {
        let original = try documento(atajos: nil)
        let datos = try JSONEncoder().encode(original)
        let texto = String(decoding: datos, as: UTF8.self)
        #expect(!texto.contains("atajosPersonalizados"))
        let leido = try JSONDecoder().decode(DocumentoBrida.self, from: datos)
        #expect(integridadValida(leido))
    }

    @Test("Una copia con atajos verifica y conserva las asignaciones")
    func copiaConAtajosVerifica() throws {
        let asignaciones = ["ver.buscar": AsignacionAtajo(CombinacionAtajo("j", comando: true))]
        let datos = try JSONEncoder().encode(try documento(atajos: asignaciones))
        let leido = try JSONDecoder().decode(DocumentoBrida.self, from: datos)
        #expect(integridadValida(leido))
        #expect(leido.ajustesExtendidos?.atajosPersonalizados == asignaciones)
    }
}

// MARK: - 25 comandos, ámbitos y valor vigente

@Suite("Catálogo completo y valor vigente", .estadoDePruebaPropio)
struct AtajosRonda2Tests {

    @Test("Los 24 comandos del catálogo son reasignables y cada fila de la Ayuda es uno de ellos")
    func catalogoCompleto() {
        #expect(CatalogoAtajos.editables.count == 24)
        #expect(Set(CatalogoAtajos.editables.map(\.id)).count == 24)
        let filas = AtajosBrida.todos
        #expect(filas.count == CatalogoAtajos.editables.count)
        #expect(filas.allSatisfy { CatalogoAtajos.esEditable($0.comando) }, "ninguna fila queda fija")
    }

    @Test("Los valores de fábrica no chocan entre sí ni con lo reservado, y la copia de fábrica se acepta")
    func fabricaEsValida() throws {
        for comando in CatalogoAtajos.editables {
            #expect(CatalogoAtajos.conflictos(para: comando.id, comando.defecto, asignaciones: [:]).isEmpty,
                    "\(comando.id) choca con sus valores de fábrica")
        }
        let resultado = try CopiaAtajos.validar([:])
        #expect(resultado.asignaciones.isEmpty)
        #expect(resultado.ignorados.isEmpty)
    }

    @Test("Una tecla de tarjeta vale sin ⌘; una de la app exige ⌘")
    func ambitoTarjeta() {
        #expect(CombinacionAtajo("espacio").valida(en: .tarjeta))
        #expect(!CombinacionAtajo("espacio").valida(en: .aplicacion))
        #expect(CombinacionAtajo("izquierda").visible == "←")
        #expect(CombinacionAtajo("retorno").visible == "Retorno")
        #expect(CombinacionAtajo("esc").visible == "Esc")
        #expect(CatalogoAtajos.comando("galeria.ver")?.ambito == .tarjeta)
        #expect(CatalogoAtajos.comando("ver.buscar")?.ambito == .aplicacion)
    }

    @Test("Una tecla de tarjeta se reasigna y choca con otro comando de tarjeta")
    @MainActor
    func reasignaTeclaDeTarjeta() {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        #expect(almacen.asignar(CombinacionAtajo("x"), a: "galeria.ver").isEmpty)
        #expect(almacen.texto(de: "galeria.ver") == "X")
        #expect(!almacen.asignar(CombinacionAtajo("x"), a: "galeria.copiar").isEmpty)
        #expect(almacen.texto(de: "galeria.copiar") == "⌘C", "el conflicto no cambia el comando")
    }

    @Test("El texto vigente llega a la barra, la copia, la Ayuda y las intenciones tras reasignar")
    @MainActor
    func textoVigente() {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        almacen.asignar(CombinacionAtajo("j", comando: true), a: "ver.buscar")
        almacen.asignar(CombinacionAtajo("l", comando: true), a: "ver.alternar-navegacion")
        #expect(almacen.texto(de: "ver.buscar") == "⌘J", "barra y tooltip")
        #expect(almacen.texto(de: "ver.alternar-navegacion") == "⌘L", "barra y tooltip de navegación")
        #expect(almacen.documentacion["buscar"] == "⌘J", "copia y Ajustes")
        #expect(almacen.documentacion["columnas"] == "⌘L", "copia y Ajustes")
        #expect(AtajosBrida.lista(almacen.asignaciones).first { $0.comando == "ver.buscar" }?.atajo == "⌘J")
        let guardadas = AlmacenAtajos.guardadas(en: suite.defaults)
        #expect(CatalogoAtajos.combinacion(de: "ver.buscar", asignaciones: guardadas)?.visible == "⌘J",
                "las intenciones leen el valor persistido")
    }

    @Test("El resumen de secciones no inventa un rango cuando alguna cambió")
    @MainActor
    func resumenSecciones() throws {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        #expect(almacen.documentacion["seccion"] == "⌘1 … ⌘9")
        let seccion = try #require(Seccion.todas.first { $0.numeroAtajo != nil })
        almacen.asignar(CombinacionAtajo("j", comando: true), a: "ver.seccion.\(seccion.id)")
        #expect(almacen.documentacion["seccion"] == "Personalizados: 1")
    }

    @Test("Restaurar con un mapa vacío vuelve a los valores de fábrica")
    @MainActor
    func mapaVacioEsFabrica() throws {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        almacen.asignar(CombinacionAtajo("j", comando: true), a: "ver.buscar")
        try almacen.restaurar([:])
        #expect(almacen.asignaciones.isEmpty)
        #expect(almacen.texto(de: "ver.buscar") == "⌘K")
    }

    @Test("Cerrar ventana queda fuera del catálogo y macOS reserva ⌘W y ⌘⌥W para cerrar")
    func cerrarVentanaFijo() {
        #expect(CatalogoAtajos.comando("ventana.cerrar") == nil)
        for combinacion in [CombinacionAtajo("w", comando: true), CombinacionAtajo("w", comando: true, opcion: true)] {
            let conflictos = CatalogoAtajos.conflictos(para: "ver.buscar", combinacion, asignaciones: [:])
            #expect(conflictos.contains { $0.comandoId == nil && $0.explicacion.contains("macOS") })
        }
    }

    @Test("Asignar ⌘W a un comando se rechaza y no guarda nada")
    func asignarCommandWRechazada() {
        let suite = SuiteAislada()
        let almacen = AlmacenAtajos(defaults: suite.defaults)
        let conflictos = almacen.asignar(CombinacionAtajo("w", comando: true), a: "ver.buscar")
        #expect(conflictos.contains { $0.explicacion.contains("macOS") })
        #expect(almacen.combinacion(de: "ver.buscar") == CombinacionAtajo("k", comando: true))
    }

    @Test("Una copia con el id de Cerrar ventana, de una versión anterior, se omite sin error")
    func copiaCerrarVentanaOmitida() throws {
        let texto = """
        {"version":1,"asignaciones":{"ventana.cerrar":{"combinacion":{"tecla":"l","comando":true,"control":false,"opcion":false,"mayusculas":false}}}}
        """
        let resultado = try CopiaAtajos.analizar(Data(texto.utf8))
        #expect(resultado.ignorados == ["ventana.cerrar"])
        #expect(resultado.asignaciones.isEmpty)
    }

    @Test("La galería reserva ⌘⏎ del Estudio y macOS reserva ⌘C para los comandos nuevos")
    func reservadosNuevos() {
        let estudio = CatalogoAtajos.conflictos(para: "ver.buscar", CombinacionAtajo("retorno", comando: true),
                                                asignaciones: [:])
        #expect(estudio.contains { $0.explicacion.contains("Estudio") })
        let copiar = CatalogoAtajos.conflictos(para: "ver.buscar", CombinacionAtajo("c", comando: true),
                                               asignaciones: [:])
        #expect(copiar.contains { $0.explicacion.contains("macOS") })
    }

    @Test("El motivo de un error de copia se puede poner en un mensaje")
    func motivoLegible() {
        #expect(!ErrorCopiaAtajos.formato.motivo.isEmpty)
        #expect(ErrorCopiaAtajos.version.motivo.contains("versión"))
    }
}
