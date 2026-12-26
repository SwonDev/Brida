//
//  DeshacerBridaTests.swift — deshacer/rehacer universal
//
//  Cubre la pila (orden LIFO, límite, verificación del estado antes de cada
//  paso, convivencia con diálogos) y una vía real por almacén
//  (favoritos y colecciones, LoRAs, recetas y ajustes). Mover y perfiles, que
//  dependen del backend, están en `DeshacerViaRealTests`.
//

import Foundation
import AppKit
import SwiftUI
import Testing
@testable import GestorModelos
import GestorModelosCore

@MainActor
private final class InterruptorPersistencia {
    var falla = false
}

@Suite("Pila de deshacer/rehacer", .serialized, .estadoDePruebaPropio)
struct DeshacerPilaTests {

    @Test("Paneles, hojas nativas y ventanas ajenas no habilitan el deshacer de Brida")
    func contextoVentanaNativaBloqueaDeshacer() {
        let principal = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        let otra = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)

        #expect(contextoVentanaPermiteDeshacer(keyWindow: principal, mainWindow: principal, modalWindow: nil))
        #expect(!contextoVentanaPermiteDeshacer(keyWindow: otra, mainWindow: principal, modalWindow: nil))
        #expect(!contextoVentanaPermiteDeshacer(keyWindow: panel, mainWindow: principal, modalWindow: nil))
        #expect(!contextoVentanaPermiteDeshacer(keyWindow: principal, mainWindow: principal, modalWindow: panel))
        #expect(!contextoVentanaPermiteDeshacer(keyWindow: nil, mainWindow: principal, modalWindow: nil))
    }

    /// Caja de referencia para que la clausura de la pila pueda restaurar el valor.
    private final class Caja<T> { var valor: T; init(_ valor: T) { self.valor = valor } }

    /// Acción mínima sobre un valor: el estado se restaura por valor exacto.
    private func registrar(
        _ pila: PilaDeshacer, _ estado: Caja<Int>, tipo: TipoAccionDeshacer,
        titulo: String, valor: Int
    ) {
        let antes = estado.valor
        pila.registrar(titulo: titulo, tipo: tipo, antes: antes, despues: valor,
                       actual: { estado.valor }) { estado.valor = $0 }
        estado.valor = valor
    }

    @Test("Deshacer y rehacer repone el valor exacto y mueve la entrada entre pilas")
    func ciclo() async {
        let pila = PilaDeshacer()
        let estado = Caja(1)
        registrar(pila, estado, tipo: .ajustes, titulo: "cambiar tema", valor: 2)

        #expect(estado.valor == 2)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.tituloDeshacer == "Deshacer cambiar tema")
        #expect(pila.tituloRehacer == nil)

        #expect(await pila.deshacer())
        #expect(estado.valor == 1)
        #expect(pila.conteoDeshacer == 0)
        #expect(pila.tituloRehacer == "Rehacer cambiar tema")

        #expect(await pila.rehacer())
        #expect(estado.valor == 2)
        #expect(pila.conteoRehacer == 0)
    }

    @Test("Varias acciones se deshacen en orden LIFO y se rehacen en el inverso")
    func ordenLIFO() async {
        let pila = PilaDeshacer()
        let estado = Caja(0)
        registrar(pila, estado, tipo: .favoritos, titulo: "primero", valor: 1)
        registrar(pila, estado, tipo: .colecciones, titulo: "segundo", valor: 2)
        registrar(pila, estado, tipo: .loras, titulo: "tercero", valor: 3)

        #expect(pila.historial == ["primero", "segundo", "tercero"])
        #expect(await pila.deshacer())
        #expect(estado.valor == 2)
        #expect(pila.tituloDeshacer == "Deshacer segundo")
        #expect(await pila.deshacer())
        #expect(estado.valor == 1)
        #expect(await pila.deshacer())
        #expect(estado.valor == 0)
        #expect(await pila.deshacer() == false)
        #expect(estado.valor == 0)

        #expect(await pila.rehacer())
        #expect(estado.valor == 1)
        #expect(await pila.rehacer())
        #expect(estado.valor == 2)
        #expect(await pila.rehacer())
        #expect(estado.valor == 3)
        #expect(await pila.rehacer() == false)
    }

    @Test("Una acción nueva descarta el camino de rehacer")
    func nuevaAccionCortaElRehacer() async {
        let pila = PilaDeshacer()
        let estado = Caja(0)
        registrar(pila, estado, tipo: .ajustes, titulo: "vieja", valor: 1)
        #expect(await pila.deshacer())
        #expect(pila.conteoRehacer == 1)
        registrar(pila, estado, tipo: .ajustes, titulo: "nueva", valor: 5)
        #expect(pila.conteoRehacer == 0)
        #expect(pila.tituloDeshacer == "Deshacer nueva")
        #expect(await pila.rehacer() == false)
        #expect(estado.valor == 5)
    }

    @Test("El límite conserva solo las últimas acciones")
    func limiteDePila() async {
        let pila = PilaDeshacer(limite: 3)
        let estado = Caja(0)
        for n in 1...5 {
            registrar(pila, estado, tipo: .favoritos, titulo: "acción \(n)", valor: n)
        }
        #expect(pila.conteoDeshacer == 3)
        #expect(pila.historial == ["acción 3", "acción 4", "acción 5"])
        #expect(await pila.deshacer())
        #expect(await pila.deshacer())
        #expect(await pila.deshacer())
        #expect(estado.valor == 2)
        #expect(await pila.deshacer() == false)
        #expect(pila.conteoRehacer == 3)
    }

    @Test("Un cambio sin diferencia no entra en la pila")
    func sinCambioNoSeRegistra() {
        let pila = PilaDeshacer()
        let estado = Caja(7)
        registrar(pila, estado, tipo: .perfiles, titulo: "sin cambio", valor: 7)
        #expect(pila.conteoDeshacer == 0)
        #expect(pila.tituloDeshacer == nil)
    }

    @Test("Si el estado cambió sin registrarse, deshacer no lo pisa y deja el aviso")
    func estadoModificadoNoSePisa() async {
        let pila = PilaDeshacer()
        let estado = Caja(0)
        registrar(pila, estado, tipo: .favoritos, titulo: "asignar colección", valor: 1)
        estado.valor = 9
        #expect(await pila.deshacer() == false)
        #expect(estado.valor == 9)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.avisoRechazo?.contains("asignar colección") == true)
    }

    @Test("Un paso asíncrono que no confirma deja la acción en su pila")
    func pasoNoConfirmado() async {
        let pila = PilaDeshacer()
        pila.registrarAccion(titulo: "mover modelo", tipo: .mover,
                             deshacer: { false }, rehacer: { true })
        #expect(await pila.deshacer() == false)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.conteoRehacer == 0)
        #expect(pila.avisoRechazo != nil)
    }

    @Test("Con un diálogo abierto no se deshace ni se rehace, y el menú se deshabilita")
    func convivenciaConDialogos() async {
        let pila = PilaDeshacer()
        let estado = Caja(0)
        registrar(pila, estado, tipo: .renombrar, titulo: "renombrar colección", valor: 1)
        #expect(pila.puedeDeshacer)

        pila.abrirDialogo()
        #expect(pila.hayDialogoAbierto)
        #expect(!pila.puedeDeshacer)
        #expect(await pila.deshacer() == false)
        #expect(estado.valor == 1)
        #expect(pila.conteoDeshacer == 1)
        // El título sigue disponible para el menú, pero la entrada está gris.
        #expect(pila.tituloDeshacer == "Deshacer renombrar colección")

        pila.cerrarDialogo()
        #expect(!pila.hayDialogoAbierto)
        #expect(pila.puedeDeshacer)
        #expect(await pila.deshacer())
        #expect(estado.valor == 0)

        // Dos hojas a la vez: cerrar una no desbloquea la pila.
        pila.abrirDialogo()
        pila.abrirDialogo()
        pila.cerrarDialogo()
        #expect(pila.hayDialogoAbierto)
        #expect(await pila.rehacer() == false)
        pila.cerrarDialogo()
        #expect(await pila.rehacer())
        #expect(estado.valor == 1)
    }

    @Test("Cualquier hoja presentada por Brida bloquea la pila hasta cerrar la última capa")
    func presentadorBridaBloqueaPilaGlobal() async {
        let pila = PilaDeshacer()
        let presentador = SuperposicionesBrida(pilaDeshacer: pila)
        let estado = Caja(0)
        registrar(pila, estado, tipo: .favoritos, titulo: "quitar favorito", valor: 1)
        let primera = UUID()
        let segunda = UUID()
        func capa(_ id: UUID, _ titulo: String) -> SuperposicionesBrida.Capa {
            .init(id: id, tipo: .hoja, titulo: titulo, contenido: AnyView(Text(titulo)), cerrar: {})
        }

        presentador.mostrar(capa(primera, "Renombrar colección Trabajo"))
        #expect(pila.hayDialogoAbierto)
        #expect(!pila.puedeDeshacer)
        let botones = BotonesDeshacerBrida(pila: pila)
        #expect(botones.deshacerDeshabilitado)
        #expect(botones.rehacerDeshabilitado)
        #expect(await pila.deshacer() == false)
        #expect(estado.valor == 1)
        presentador.mostrar(capa(segunda, "Confirmación"))
        presentador.quitar(primera)
        #expect(pila.hayDialogoAbierto)
        presentador.quitar(segunda)
        #expect(!pila.hayDialogoAbierto)
        #expect(await pila.deshacer())
        #expect(estado.valor == 0)
    }

    @Test("Vaciar deja la pila lista para otra sesión")
    func vaciar() {
        let pila = PilaDeshacer()
        let estado = Caja(0)
        registrar(pila, estado, tipo: .mover, titulo: "mover modelo", valor: 1)
        pila.vaciar()
        #expect(pila.conteoDeshacer == 0)
        #expect(pila.conteoRehacer == 0)
        #expect(pila.tituloDeshacer == nil)
    }
}

@Suite("Vía real de los almacenes", .serialized, .estadoDePruebaPropio)
struct DeshacerAlmacenesTests {
    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-r604-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Favoritos y colecciones vuelven exactamente al estado anterior")
    func favoritosYColecciones() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pila = PilaDeshacer()
        let favoritos = AlmacenFavoritos(directorio: carpeta, deshacer: pila)

        let inicial = favoritos.estado
        favoritos.crearColeccion("Trabajo")
        let conColeccion = favoritos.estado
        #expect(pila.tituloDeshacer == "Deshacer crear colección")
        #expect(pila.tipoDeshacer == .colecciones)

        favoritos.renombrarColeccion(conColeccion.colecciones[0].id, nombre: "Oficina")
        let renombrada = favoritos.estado
        #expect(pila.tituloDeshacer == "Deshacer renombrar colección")
        #expect(pila.tipoDeshacer == .renombrar)

        let favorito = FavoritoBrida(proveedor: .hf, modeloId: "org/modelo", titulo: "Modelo", modalidad: "texto")
        favoritos.agregar(favorito)
        #expect(pila.tituloDeshacer == "Deshacer añadir favorito")
        #expect(pila.tipoDeshacer == .favoritos)

        #expect(await pila.deshacer())
        #expect(favoritos.estado == renombrada)
        #expect(await pila.deshacer())
        #expect(favoritos.estado == conColeccion)
        #expect(await pila.deshacer())
        #expect(favoritos.estado == inicial)
        #expect(await pila.deshacer() == false)

        #expect(await pila.rehacer())
        #expect(favoritos.estado == conColeccion)
        #expect(await pila.rehacer())
        #expect(favoritos.estado == renombrada)
        #expect(await pila.rehacer())
        #expect(favoritos.estado.contiene(proveedor: .hf, modeloId: "org/modelo"))
    }

    @Test("Asignar, eliminar la colección y deshacer no resucita la colección ni pisa el resto")
    func eliminarColeccionSeDeshace() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pila = PilaDeshacer()
        let favoritos = AlmacenFavoritos(directorio: carpeta, deshacer: pila)
        favoritos.crearColeccion("Temporal")
        let conColeccion = favoritos.estado
        let coleccion = conColeccion.colecciones[0].id
        let favorito = FavoritoBrida(proveedor: .hf, modeloId: "org/modelo", titulo: "Modelo", modalidad: "texto")
        favoritos.agregar(favorito)
        favoritos.asignar(coleccionId: coleccion, proveedor: .hf, modeloId: "org/modelo")
        let asignado = favoritos.estado

        favoritos.eliminarColeccion(coleccion)
        #expect(favoritos.estado.colecciones.isEmpty)
        #expect(pila.tituloDeshacer == "Deshacer eliminar colección")

        #expect(await pila.deshacer())
        #expect(favoritos.estado == asignado)
        #expect(favoritos.estado.colecciones.count == 1)
        #expect(await pila.deshacer())
        // Deshacer la asignación devuelve al estado con el favorito y sin colección asignada.
        #expect(favoritos.estado.favoritos.first?.coleccionId == nil)
        #expect(favoritos.estado.favoritos.count == 1)
    }

    @Test("Los pesos de una LoRA se deshacen y rehacen por valor exacto")
    func loras() async throws {
        let pila = PilaDeshacer()
        let estudio = AlmacenEstudio(deshacer: pila)
        let lora = LoRAEnPila(id: "lora-1", nombre: "Detalle", familia: nil, base: nil, sha256: nil)
        estudio.loras = [lora]
        let inicial = estudio.loras
        estudio.pesoLoRA("lora-1", modelo: 0.75, clip: 0.5)
        let ajustada = estudio.loras
        #expect(ajustada != inicial)
        #expect(pila.tituloDeshacer == "Deshacer ajustar peso de LoRA")
        #expect(pila.tipoDeshacer == .loras)
        #expect(await pila.deshacer())
        #expect(estudio.loras == inicial)
        #expect(await pila.rehacer())
        #expect(estudio.loras == ajustada)
    }

    @Test("Quitar una LoRA se deshace reponiendo la lista exacta")
    func quitarLoRA() async throws {
        let pila = PilaDeshacer()
        let estudio = AlmacenEstudio(deshacer: pila)
        estudio.loras = [
            LoRAEnPila(id: "lora-1", nombre: "Detalle", familia: nil, base: nil, sha256: nil),
            LoRAEnPila(id: "lora-2", nombre: "Estilo", familia: nil, base: nil, sha256: nil),
        ]
        let inicial = estudio.loras
        estudio.quitarLoRA("lora-1")
        #expect(estudio.loras.count == 1)
        #expect(pila.tituloDeshacer == "Deshacer quitar LoRA")
        #expect(await pila.deshacer())
        #expect(estudio.loras == inicial)
    }

    @Test("Un cambio de tema se deshace y rehace sin registrar la restauración")
    func ajustes() async throws {
        let defaults = DefaultsDePrueba.nuevo()
        let pila = PilaDeshacer()
        let interruptor = InterruptorPersistencia()
        let preferencias = PreferenciasApp(defaults: defaults, deshacer: pila) { tema in
            guard !interruptor.falla else { return false }
            defaults.set(tema.rawValue, forKey: "tema")
            return defaults.string(forKey: "tema") == tema.rawValue
        }
        let inicial = preferencias.tema
        preferencias.tema = TemaBrida.laca
        #expect(pila.tituloDeshacer == "Deshacer cambiar tema")
        #expect(pila.tipoDeshacer == .ajustes)
        #expect(pila.conteoDeshacer == 1)
        let temaGuardado = defaults.string(forKey: "tema")
        interruptor.falla = true
        #expect(await pila.deshacer() == false)
        #expect(preferencias.tema == TemaBrida.laca)
        #expect(defaults.string(forKey: "tema") == temaGuardado)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.avisoRechazo?.contains("No se pudo deshacer") == true)
        interruptor.falla = false
        #expect(await pila.deshacer())
        #expect(preferencias.tema == inicial)
        #expect(pila.conteoDeshacer == 0)
        #expect(pila.conteoRehacer == 1)
        #expect(await pila.rehacer())
        #expect(preferencias.tema == TemaBrida.laca)
        #expect(pila.conteoRehacer == 0)
    }

    @Test("Si falla la escritura de favoritos, no cambia ni el archivo, ni la interfaz ni la pila")
    func favoritosFalloPersistenciaCoherente() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pila = PilaDeshacer()
        let interruptor = InterruptorPersistencia()
        let almacen = AlmacenFavoritos(directorio: carpeta, deshacer: pila) { datos, destino in
            guard !interruptor.falla else { throw CocoaError(.fileWriteNoPermission) }
            try datos.write(to: destino, options: .atomic)
        }
        let favorito = FavoritoBrida(proveedor: .hf, modeloId: "r604-persistencia",
                                     titulo: "Modelo de prueba", modalidad: "texto",
                                     coleccionId: nil, anadido: "2026-12-02T00:00:00Z")

        interruptor.falla = true
        #expect(!almacen.agregar(favorito))
        #expect(almacen.estado.favoritos.isEmpty)
        #expect(pila.conteoDeshacer == 0)
        #expect(pila.avisoRechazo?.contains("No se guardaron los favoritos") == true)
        #expect(!FileManager.default.fileExists(atPath: carpeta.appendingPathComponent("favoritos.json").path))

        interruptor.falla = false
        #expect(almacen.agregar(favorito))
        let estadoPersistido = try Data(contentsOf: carpeta.appendingPathComponent("favoritos.json"))
        let estadoEnMemoria = almacen.estado
        #expect(pila.conteoDeshacer == 1)

        interruptor.falla = true
        #expect(await pila.deshacer() == false)
        #expect(almacen.estado == estadoEnMemoria)
        #expect(try Data(contentsOf: carpeta.appendingPathComponent("favoritos.json")) == estadoPersistido)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.conteoRehacer == 0)
        #expect(pila.avisoRechazo?.contains("No se pudo deshacer") == true)
    }

    @Test("Renombrar y eliminar colección notifican el fallo sin alterar disco, estado ni pila")
    func renombrarYColeccionesFalloPersistenciaCoherente() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pila = PilaDeshacer()
        let interruptor = InterruptorPersistencia()
        let archivo = carpeta.appendingPathComponent("favoritos.json")
        let almacen = AlmacenFavoritos(directorio: carpeta, deshacer: pila) { datos, destino in
            guard !interruptor.falla else { throw CocoaError(.fileWriteNoPermission) }
            try datos.write(to: destino, options: .atomic)
        }
        almacen.crearColeccion("Trabajo")
        let idColeccion = try #require(almacen.estado.colecciones.first?.id)
        let favorito = FavoritoBrida(proveedor: .hf, modeloId: "r604-renombrar",
                                     titulo: "Modelo", modalidad: "texto",
                                     coleccionId: idColeccion, anadido: "2026-12-02T00:00:00Z")
        almacen.agregar(favorito)
        pila.vaciar()
        let estadoOriginal = almacen.estado
        let archivoOriginal = try Data(contentsOf: archivo)
        interruptor.falla = true

        #expect(!almacen.renombrarColeccion(idColeccion, nombre: "Oficina"))
        #expect(almacen.estado == estadoOriginal)
        #expect(try Data(contentsOf: archivo) == archivoOriginal)
        #expect(pila.conteoDeshacer == 0)
        #expect(pila.avisoRechazo?.contains("No se guardaron los favoritos") == true)

        #expect(!almacen.actualizar(proveedor: .hf, modeloId: "r604-renombrar",
                                    titulo: "Modelo renombrado", modalidad: "texto",
                                    coleccionId: idColeccion))
        #expect(almacen.estado == estadoOriginal)
        #expect(try Data(contentsOf: archivo) == archivoOriginal)
        #expect(pila.conteoDeshacer == 0)
        #expect(pila.avisoRechazo?.contains("No se guardaron los favoritos") == true)

        almacen.eliminarColeccion(idColeccion)
        #expect(almacen.estado == estadoOriginal)
        #expect(try Data(contentsOf: archivo) == archivoOriginal)
        #expect(pila.conteoDeshacer == 0)
        #expect(pila.avisoRechazo?.contains("No se guardaron los favoritos") == true)
    }

    @Test("Añadir y quitar una receta de proyecto se deshacen por valor exacto")
    func recetas() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pila = PilaDeshacer()
        let almacen = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")),
            deshacer: pila)
        let proyecto = try almacen.crear(nombre: "Brida nueva")
        let inicial = almacen.proyectos
        let receta = RecetaProyecto(nombre: "Ruta", modalidad: .chat, indicacion: "Explora reorganizar")
        try almacen.agregarReceta(receta, a: proyecto.id)
        let conReceta = almacen.proyectos
        #expect(pila.tituloDeshacer == "Deshacer añadir receta")
        #expect(pila.tipoDeshacer == .recetas)
        #expect(await pila.deshacer())
        #expect(almacen.proyectos == inicial)
        #expect(await pila.rehacer())
        #expect(almacen.proyectos == conReceta)

        let idReceta = try #require(conReceta.first?.recetasProyecto.first?.id)
        try almacen.quitarReceta(idReceta, de: proyecto.id)
        #expect(pila.tituloDeshacer == "Deshacer quitar receta")
        #expect(await pila.deshacer())
        #expect(almacen.proyectos == conReceta)
    }

    @Test("Si falla la restauración de una receta, no publica el snapshot en memoria ni avanza la pila")
    func recetasFalloPersistenciaCoherente() async throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("proyectos.json")
        let pila = PilaDeshacer()
        let almacen = AlmacenProyectos(repositorio: RepositorioProyectosLocal(archivo: archivo), deshacer: pila)
        let proyecto = try almacen.crear(nombre: "Persistencia")
        let antes = almacen.proyectos
        try almacen.agregarReceta(RecetaProyecto(nombre: "Temporal", modalidad: .chat,
                                                  indicacion: "Comprobar persistencia"), a: proyecto.id)
        let despues = almacen.proyectos
        let respaldoCarpeta = carpeta.appendingPathExtension("guardada")
        try FileManager.default.moveItem(at: carpeta, to: respaldoCarpeta)
        guard FileManager.default.createFile(atPath: carpeta.path, contents: Data("obstrucción".utf8)) else {
            try FileManager.default.moveItem(at: respaldoCarpeta, to: carpeta)
            Issue.record("No se pudo preparar el fallo de escritura aislado")
            return
        }
        defer {
            try? FileManager.default.removeItem(at: carpeta)
            try? FileManager.default.moveItem(at: respaldoCarpeta, to: carpeta)
        }

        #expect(await pila.deshacer() == false)
        #expect(almacen.proyectos == despues)
        #expect(almacen.proyectos != antes)
        #expect(pila.conteoDeshacer == 1)
        #expect(pila.conteoRehacer == 0)
        #expect(pila.avisoRechazo?.contains("No se pudo deshacer") == true)
        #expect(almacen.mensajeError != nil)
    }
}
