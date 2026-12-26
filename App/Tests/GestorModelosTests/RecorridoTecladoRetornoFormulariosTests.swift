//
//  RecorridoTecladoRetornoFormulariosTests.swift — Intro guarda en los formularios de Favoritos y Perfiles
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

private struct RaizFavoritos: View {
    let favoritos: AlmacenFavoritos
    let estado: EstadoSecciones
    let gestor: GestorVentanasFicha
    let superposiciones: SuperposicionesBrida
    let almacen: AlmacenApp
    let defaults: UserDefaults
    let idioma: IdiomaApp

    var body: some View {
        ZStack {
            VistaFavoritos()
            CapaSuperposiciones()
        }
        .environment(favoritos)
        .environment(estado)
        .environment(gestor)
        .environment(superposiciones)
        .environment(almacen)
        .environment(AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorDoble { _ in nil })))
        .environment(PreferenciasApp(defaults: defaults))
        .environment(idioma)
        .environment(\.locale, idioma.locale)
        .environment(\.reducirMovimientoBrida, true)
        .defaultAppStorage(defaults)
    }
}

private struct RaizPerfil: View {
    let almacen: AlmacenApp
    let defaults: UserDefaults

    var body: some View {
        EditarPerfilVista(fila: FilaPerfilInferencia(id: "org/modelo", nombre: "Modelo", motor: "mlx",
                                                     modalidad: "chat", perfil: PerfilInferenciaBrida(),
                                                     personalizado: false, activo: false))
        .environment(almacen)
        .environment(PreferenciasApp(defaults: defaults))
        .environment(SuperposicionesBrida(pilaDeshacer: PilaDeshacer()))
        .environment(\.reducirMovimientoBrida, true)
        .defaultAppStorage(defaults)
    }
}

@Suite("Recorrido de teclado · Retorno en formularios", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RecorridoTecladoRetornoFormulariosTests {

    @Test("Intro guarda el alta de favorito y el nombre de una colección")
    func introGuardaFavoritos() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("retorno-favoritos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let defaults = DefaultsDePrueba.nuevo()
        let favoritos = AlmacenFavoritos(directorio: carpeta, semillaCaptura: false, deshacer: PilaDeshacer())
        #expect(favoritos.crearColeccion("vieja"))
        #expect(favoritos.agregar(FavoritoBrida(proveedor: .hf, modeloId: "org/modelo", titulo: "Modelo")))
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                             lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        let estado = EstadoSecciones(defaults: defaults)
        estado.seccion = Seccion.todasPorId["favoritos"] ?? .inicio
        let gestor = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: "es"), activar: true)
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let escena = EscenaArbol(RaizFavoritos(favoritos: favoritos, estado: estado, gestor: gestor,
                                               superposiciones: superposiciones, almacen: app,
                                               defaults: defaults, idioma: idioma))
        defer {
            escena.cerrar()
            RegistroIdiomaActivo.compartido.restablecer()
        }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()

        let anadir = TextosZona02d.t("favoritos.anadir")
        let botonAnadir = await escena.esperar { escena.pulsar(anadir) }
        #expect(botonAnadir, "El botón «Añadir» está en Favoritos: \(escena.textos.prefix(25))")
        let altaAbierta = await escena.esperar { superposiciones.capas.count == 1 }
        #expect(altaAbierta, "La hoja de alta se abre")

        TeclasRetorno.intro(en: escena.ventana)
        let errorId = TextosZona02d.t("favoritos.error-id-vacio")
        let avisoAlta = await escena.esperar { escena.textos.contains(errorId) }
        #expect(avisoAlta, "Intro en el alta sin identificador muestra la validación")

        TeclasRetorno.escape(en: escena.ventana)
        let cerrada = await escena.esperar { superposiciones.capas.isEmpty }
        #expect(cerrada, "Esc cierra la hoja de alta")

        let renombrar = TextosZona02d.t("favoritos.renombrar-accesible", "vieja")
        let botonRenombrar = await escena.esperar { escena.pulsar(renombrar) }
        #expect(botonRenombrar, "La colección ofrece renombrarse")
        let renombrarAbierto = await escena.esperar { superposiciones.capas.count == 1 }
        #expect(renombrarAbierto, "La hoja de renombrar se abre")

        TeclasRetorno.intro(en: escena.ventana)
        let errorRenombrar = TextosZona02d.t("favoritos.error-renombrar")
        let avisoRenombrar = await escena.esperar { escena.textos.contains(errorRenombrar) }
        #expect(avisoRenombrar, "Intro guarda el nombre y avisa de que la colección ya existe")
    }

    @Test("Intro ejecuta «Guardar» en la hoja de perfil de inferencia")
    func introGuardaPerfil() async throws {
        let defaults = DefaultsDePrueba.nuevo()
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                             lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        let escena = EscenaArbol(RaizPerfil(almacen: app, defaults: defaults))
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()

        TeclasRetorno.intro(en: escena.ventana)
        let error = TextosZona02a.t("zona02a.almacenappperfilesswift.003")
        let visible = await escena.esperar { escena.textos.contains(error) }
        #expect(visible, "Intro ejecuta «Guardar»: el almacén sin perfiles informa del error")
    }
}
