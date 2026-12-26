//
//  ComandosBridaTests.swift — menú completo y atajos de galería
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

// MARK: - Helpers

private func estadoCon(tema: BaseEstilo = .brida, modoVista: ModoVistaCivitai = .rejilla,
                       hayModelos: Bool = true, motivoActuar: String? = nil,
                       hayFicha: Bool = false, hayFichaALaVista: Bool = true,
                       columnas: NavigationSplitViewVisibility = .all) -> EstadoMenuBrida {
    EstadoMenuBrida(
        columnas: columnas,
        tema: tema,
        modoVista: modoVista,
        hayModelos: hayModelos,
        motivoActuarSobreModelos: motivoActuar,
        hayFichaAbierta: hayFicha,
        hayFichaALaVista: hayFichaALaVista
    )
}

// MARK: - Menú completo

@Suite("Menú de la app completo", .estadoDePruebaPropio)
struct ComandosBridaTests {

    @Test("Todos los atajos de la app aparecen en la Ayuda, sin duplicados")
    func catalogoCerrado() {
        let todos = AtajosBrida.todos
        #expect(!todos.isEmpty)
        #expect(Set(todos.map(\.id)).count == todos.count, "IDs duplicados en la Ayuda")
        #expect(Set(todos.map(\.atajo)).count == todos.count, "Atajos duplicados en la Ayuda")
        for atajo in ["⌘0", "⌘K", "⌘,", "⌘⇧O", "⌘M", "⌘⇧?"] {
            #expect(todos.contains { $0.atajo == atajo }, "Falta documentar \(atajo)")
        }
        for intencion in [IntencionAtajoGaleria.abrirFicha, .planificar, .copiar, .filtrar,
                           .mover(direccion: 1), .verMuestra, .cancelar] {
            #expect(todos.contains { $0.atajo == textoDefecto(intencion) }, "Falta documentar \(textoDefecto(intencion))")
        }
    }

    @Test("Los ocho menús exigidos están representados")
    func gruposDeMenu() {
        let grupos = Set(items(estado: estadoCon()).map(\.grupo))
        for grupo in ["Brida", "Archivo", "Edición", "Ver", "Modelo", "Ventana", "Ayuda"] {
            #expect(grupos.contains(grupo), "Falta el menú \(grupo)")
        }
    }

    @Test("Las secciones con atajo ⌘1–⌘9 están todas en la Ayuda")
    func seccionesDocumentadas() {
        let todos = AtajosBrida.todos
        for seccion in Seccion.todas where seccion.numeroAtajo != nil {
            #expect(todos.contains { $0.atajo == "⌘\(seccion.numero)" },
                    "Falta documentar \(seccion.titulo) (⌘\(seccion.numero))")
        }
    }

    @Test("Las entradas con atajo global no roban atajos a campos de texto")
    func atajosGlobalesSeguros() {
        // Las entradas globales deben llevar atajos de sistema, nunca de texto.
        let globales = items(estado: estadoCon()).compactMap(\.atajo)
        for atajo in globales {
            #expect(!atajo.contains("Retorno"), "No debe haber global ⌘Retorno")
            #expect(!atajo.contains("Espacio"), "No debe haber global Espacio")
            #expect(!atajo.contains("Esc"), "No debe haber global Esc")
            #expect(!atajo.contains("⌘C"), "No debe haber global ⌘C (lo gestiona la galería)")
            #expect(!atajo.contains("⌘F"), "No debe haber global ⌘F (lo gestiona la galería)")
            #expect(!atajo.contains("⌘⇧P"), "No debe haber global ⌘⇧P (lo gestiona la galería)")
        }
    }

    @Test("Cada entrada del modelo tiene título, grupo y acción, y uno de los dos modos de atajo")
    func formaDeCadaItem() {
        for item in items(estado: estadoCon()) {
            #expect(!item.id.isEmpty)
            #expect(!item.titulo.isEmpty)
            #expect(!item.grupo.isEmpty)
            if let atajo = item.atajo {
                #expect(!atajo.isEmpty)
                #expect(item.claveAtajo != nil, "La entrada \(item.id) lleva atajo sin tecla asociada")
            } else {
                #expect(item.claveAtajo == nil)
            }
        }
    }

    @Test("Los items deshabilitados siempre comunican el motivo")
    func motivoDelEstado() {
        // Sin modelos: Modelo cargar/benchmark/abrir-en
        // y Modelo planificar nacen deshabilitados con motivo.
        let sinModelos = items(estado: estadoCon(hayModelos: false))
        for id in ["modelo.cargar", "modelo.benchmark",
                   "modelo.planificar", "modelo.abrir-en"] {
            let item = sinModelos.first { $0.id == id }
            #expect(item != nil, "Falta la entrada \(id)")
            #expect(item?.habilitado == false, "La entrada \(id) debería estar deshabilitada")
            #expect(item?.motivo != nil, "La entrada \(id) debe comunicar su motivo")
        }
        // Sin ficha abierta: copiar va deshabilitado con motivo.
        let sinFicha = items(estado: estadoCon(hayFicha: false)).first { $0.id == "edicion.copiar" }
        #expect(sinFicha?.habilitado == false)
        #expect(sinFicha?.motivo?.contains("tarjeta o una ficha") == true)
        // Con todo cargado: todos habilitados, excepto los controles que ya
        // están en su estado actual (la vista activa y el tema activo).
        let completo = items(estado: estadoCon(hayModelos: true, hayFicha: true))
        let enEstado = ["ver.rejilla", "ver.tema.brida"]
        for item in completo where !enEstado.contains(item.id) {
            #expect(item.habilitado, "\(item.id) debe estar habilitado")
        }
    }

    @Test("La acción bloqueada por condiciones va deshabilitada con su motivo")
    func motivoDeCondicion() {
        let motivo = "El backend no publica esta acción"
        let items = items(estado: estadoCon(motivoActuar: motivo))
        let cargar = items.first { $0.id == "modelo.cargar" }
        #expect(cargar?.habilitado == false)
        #expect(cargar?.motivo == motivo)
        let benchmark = items.first { $0.id == "modelo.benchmark" }
        #expect(benchmark?.habilitado == false)
        #expect(benchmark?.motivo == motivo)
        // Planificar no depende de la condición de actuación: solo de que haya modelos.
        let planificar = items.first { $0.id == "modelo.planificar" }
        #expect(planificar?.habilitado == true)
    }

    @Test("Acerca de Brida y las copias abren su ficha de Ajustes")
    func destinosDeAjustes() {
        let todos = items(estado: estadoCon())
        #expect(todos.first { $0.id == "brida.acerca" }?.accion == .acercarAcercaDe)
        #expect(todos.first { $0.id == "brida.ajustes" }?.accion == .acercarAjustes)
        #expect(todos.first { $0.id == "archivo.importar" }?.accion == .importar)
        #expect(todos.first { $0.id == "archivo.exportar" }?.accion == .exportar)
        #expect(destinoAjustesDeMenu(.acercarAjustes) == .seccion)
        #expect(destinoAjustesDeMenu(.acercarAcercaDe) == .ficha("acerca.panel"))
        #expect(destinoAjustesDeMenu(.importar) == .ficha("copia.panel"))
        #expect(destinoAjustesDeMenu(.exportar) == .ficha("copia.panel"))
        #expect(destinoAjustesDeMenu(.abrirURL) == nil)
    }

    @Test("Toda entrada apagada del menú dice por qué y el título lo enseña")
    func motivosVisibles() {
        for modo in [ModoVistaCivitai.rejilla, .lista] {
            for estado in [estadoCon(modoVista: modo, hayModelos: false, hayFichaALaVista: false),
                           estadoCon(modoVista: modo, hayModelos: true, hayFicha: false)] {
                for item in items(estado: estado) where !item.habilitado {
                    guard let motivo = item.motivo, !motivo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        Issue.record("La entrada \(item.id) está apagada sin motivo")
                        continue
                    }
                    #expect(tituloDeMenu(item).contains(motivo))
                }
            }
        }
        let habilitado = ItemMenuBrida(id: "x", grupo: "Ver", titulo: "Rejilla", atajo: nil,
                                       claveAtajo: nil, habilitado: true, motivo: nil,
                                       accion: .alternarVista(.rejilla))
        #expect(tituloDeMenu(habilitado) == "Rejilla")
    }

    @Test("«Nueva ventana de ficha» se apaga con su motivo si no hay ninguna a la vista")
    func ventanaDeFichaSinFicha() {
        let sin = items(estado: estadoCon(hayFichaALaVista: false)).first { $0.id == "archivo.nueva-ventana-ficha" }
        #expect(sin?.habilitado == false)
        #expect(sin?.motivo == "Abre antes la ficha de un modelo")
        let sinModelos = items(estado: estadoCon(hayModelos: false, hayFichaALaVista: true))
        #expect(sinModelos.first { $0.id == "archivo.nueva-ventana-ficha" }?.habilitado == true,
                "la ficha de un explorador se puede sacar a su ventana sin nada en el Inventario")
    }

    @Test("El estado cambia según el contexto: navegación, vista y tema")
    func contextoVisible() {
        let base = items(estado: estadoCon())
        let rejilla = base.first { $0.id == "ver.rejilla" }
        let lista = base.first { $0.id == "ver.lista" }
        #expect(rejilla?.habilitado == false, "Rejilla deshabilitada cuando ya es rejilla")
        #expect(lista?.habilitado == true)

        let enLista = items(estado: estadoCon(modoVista: .lista))
        #expect(enLista.first { $0.id == "ver.rejilla" }?.habilitado == true)
        #expect(enLista.first { $0.id == "ver.lista" }?.habilitado == false)

        let temaActual = base.filter { $0.id.hasPrefix("ver.tema.") }
        #expect(temaActual.count == BaseEstilo.allCases.count)
        #expect(temaActual.first { $0.titulo == "Tema: Brida" }?.habilitado == false)
        #expect(temaActual.filter { $0.habilitado }.count == BaseEstilo.allCases.count - 1)

        let navegacionPlegada = items(estado: estadoCon(columnas: .detailOnly))
            .first { $0.id == "ver.alternar-navegacion" }
        #expect(navegacionPlegada?.titulo == "Mostrar la navegación")
        let navegacionVisible = items(estado: estadoCon(columnas: .all))
            .first { $0.id == "ver.alternar-navegacion" }
        #expect(navegacionVisible?.titulo == "Ocultar la navegación")
    }

    @Test("Todas las entradas de temas llevan ACTION aplicarTema con el tema correcto")
    func temasCompletamenteModelados() {
        let temas = items(estado: estadoCon()).filter { $0.id.hasPrefix("ver.tema.") }
        let esperado = BaseEstilo.allCases.map { "ver.tema.\($0.id)" }
        #expect(temas.map(\.id) == esperado)
        for item in temas {
            guard case .aplicarTema(let tema) = item.accion else {
                Issue.record("Tema \(item.id) no tiene acción aplicarTema")
                continue
            }
            #expect(tema.id == String(item.id.dropFirst("ver.tema.".count)))
        }
    }

    @Test("El canal remoto reutiliza comandos y pestañas del modelo del menú")
    func catalogoRemotoUI() {
        #expect(comandoUI(id: "ver.buscar")?.id == "ver.buscar")
        #expect(comandoUI(id: "ver.tema.bosque")?.id == "ver.tema.bosque")
        #expect(comandoUI(id: "pestana.estudio.imagen")?.id == "pestana.estudio.imagen")
        #expect(comandoUI(id: "pestana.galeria.audio_voz")?.id == "pestana.galeria.audio_voz")
        #expect(comandoUI(id: "pestana.civitai.similares")?.id == "pestana.civitai.similares")
        for modo in ["ficha", "razonamiento", "diagnostico", "vision"] {
            #expect(comandoUI(id: "pestana.asistente.\(modo)")?.id == "pestana.asistente.\(modo)")
        }
        for pestana in ["instancias", "conectar"] {
            #expect(comandoUI(id: "pestana.harnesses.\(pestana)")?.id == "pestana.harnesses.\(pestana)")
        }
        for pestana in ["lista", "curvas", "benchmarks", "servidores", "novedades"] {
            #expect(comandoUI(id: "pestana.motores.\(pestana)")?.id == "pestana.motores.\(pestana)")
        }
        for modalidad in PestanaBenchmark.allCases {
            let id = "pestana.motores.benchmark_\(modalidad.rawValue)"
            #expect(comandoUI(id: id)?.id == id)
        }
        #expect(comandoUI(id: "archivo.exportar") == nil)
        #expect(comandoUI(id: "edicion.pegar") == nil)
        #expect(comandoUI(id: "ventana.cerrar") == nil)
    }

    @Test("El control de Motores distingue vistas y subpestañas de benchmark válidas")
    func controlDePestanasMotores() {
        for vista in ModoVistaMotores.allCases {
            #expect(SeleccionPestanaMotores(rawValue: vista.rawValue) == .vista(vista))
        }
        for modalidad in PestanaBenchmark.allCases {
            #expect(SeleccionPestanaMotores(rawValue: "benchmark_\(modalidad.rawValue)")
                    == .benchmark(modalidad))
        }
        #expect(SeleccionPestanaMotores(rawValue: "benchmark_ejecutar") == nil)
    }

    @Test("El modelo tiene las entradas de ventanas y ayuda exigidas")
    func ventanasAyuda() {
        let items = items(estado: estadoCon())
        #expect(items.contains { $0.id == "ventana.minimizar" })
        #expect(items.contains { $0.id == "ayuda.manual" })
        #expect(items.contains { $0.id == "brida.acerca" })
        #expect(items.contains { $0.id == "brida.ajustes" })
    }

    @Test("La búsqueda de ayuda filtra por título, atajo, grupo y detalle")
    func busquedaDeAyuda() {
        #expect(filtrarAyuda("⌘F").count == 1)
        let porTitulo = filtrarAyuda("manual")
        #expect(porTitulo.allSatisfy { $0.titulo.lowercased().contains("manual") || $0.grupo == "Ayuda" || $0.detalle?.lowercased().contains("manual") == true })
        #expect(filtrarAyuda("zzz").isEmpty)
        #expect(filtrarAyuda("").count == AtajosBrida.todos.count)
        #expect(filtrarAyuda("con foco en una tarjeta").count == AtajosBrida.todos.filter { $0.detalle?.contains("con foco") == true }.count)
    }
}

// MARK: - Atajos de galería

@Suite("Atajos de galería", .estadoDePruebaPropio)
struct AtajosGaleriaTests {

    @MainActor
    @Test("Un atajo se ejecuta cuando el foco no está en un campo de texto")
    func ejecutaFueraDeTexto() {
        var recibidas: [IntencionAtajoGaleria] = []
        let atajos = AtajosGaleria { recibidas.append($0) }
        atajos.focoEnTexto = { false }
        #expect(atajos.atajo(.abrirFicha))
        #expect(atajos.atajo(.planificar))
        #expect(atajos.atajo(.copiar))
        #expect(atajos.atajo(.filtrar))
        #expect(atajos.atajo(.mover(direccion: -1)))
        #expect(atajos.atajo(.verMuestra))
        #expect(atajos.atajo(.cancelar))
        #expect(recibidas.count == 7)
    }

    @MainActor
    @Test("Los atajos no roban el atajo a un campo de texto")
    func noRobaAtajosEnTexto() {
        var ejecutadas = 0
        let atajos = AtajosGaleria { _ in ejecutadas += 1 }
        atajos.focoEnTexto = { true }
        for intencion in [IntencionAtajoGaleria.abrirFicha, .planificar, .copiar, .filtrar,
                          .mover(direccion: 1), .verMuestra, .cancelar] {
            #expect(!atajos.atajo(intencion), "No debe ejecutar \(intencion) en texto")
        }
        #expect(ejecutadas == 0)
    }

    @MainActor
    @Test("Cada intención lleva el atajo que documenta la Ayuda")
    func intencionesDocumentadas() {
        let todas = Set(AtajosBrida.todos.map(\.atajo))
        for intencion in [IntencionAtajoGaleria.abrirFicha, .planificar, .copiar, .filtrar,
                          .mover(direccion: 1), .verMuestra, .cancelar] {
            #expect(todas.contains(textoDefecto(intencion)), "\(intencion) no está en la Ayuda")
        }
    }

    @MainActor
    @Test("La acción se ejecuta exactamente una vez por intención")
    func unaEjecuccionPorIntencion() {
        var recibidas = 0
        let atajos = AtajosGaleria { _ in recibidas += 1 }
        atajos.focoEnTexto = { false }
        atajos.atajo(.abrirFicha)
        atajos.atajo(.copiar)
        atajos.atajo(.cancelar)
        #expect(recibidas == 3)
    }
}

/// Atajo de fábrica del comando de galería que ejecuta una intención.
private func textoDefecto(_ intencion: IntencionAtajoGaleria) -> String {
    let id: String
    switch intencion {
    case .abrirFicha: id = "galeria.abrir"
    case .planificar: id = "galeria.planificar"
    case .copiar: id = "galeria.copiar"
    case .filtrar: id = "galeria.filtrar"
    case .mover(let direccion): id = direccion < 0 ? "galeria.anterior" : "galeria.siguiente"
    case .verMuestra: id = "galeria.ver"
    case .cancelar: id = "galeria.cancelar"
    }
    return CatalogoAtajos.comando(id)?.defecto.visible ?? "?"
}
