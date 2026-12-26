//
//  VentanaFichaTests.swift — ficha en ventana separada
//
//  Cubre la identidad estable de cada ficha, la restauración de ventanas con la
//  sesión y el enrutado de `brida://modelo/<id>` a la ficha concreta.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Ficha en ventana", .estadoDePruebaPropio)
@MainActor
struct VentanaFichaTests {

    // MARK: identidad

    @Test("La identidad es estable y distingue origen y modelo")
    func identidad() throws {
        let a = IdFichaModelo(origen: .inventario, id: "inkling-2-mini", titulo: "Inkling")
        let b = IdFichaModelo(origen: .inventario, id: "inkling-2-mini")
        let hf = IdFichaModelo(origen: .hf, id: "inkling-2-mini")
        #expect(a == b)
        #expect(a != hf)
        #expect(a.claveVentana != hf.claveVentana)
        #expect(a.valido)

        let datos = try JSONEncoder().encode(a)
        let vuelta = try JSONDecoder().decode(IdFichaModelo.self, from: datos)
        #expect(vuelta == a)
        #expect(vuelta.titulo == "Inkling")
    }

    @Test("La clave normaliza repos con barra y mayúsculas")
    func claveSegura() {
        #expect(IdFichaModelo.clave("Org/Modelo.Final") == "org-modelo.final")
        #expect(IdFichaModelo.clave("  GGUF//Qwen_3  ") == "gguf-qwen-3")
        #expect(IdFichaModelo.clave("///").isEmpty)
        let hf = IdFichaModelo(origen: .hf, id: IdFichaModelo.clave("Org/Modelo"),
                               referencia: "Org/Modelo")
        #expect(hf.valido)
        #expect(hf.referencia == "Org/Modelo")
    }

    @Test("Se rechazan ids que no cumplen el formato cerrado")
    func idsInvalidos() {
        for id in ["", "Mayusculas", "inicio.", ".inicio", "a..b", "con espacio",
                   String(repeating: "a", count: 129)] {
            #expect(!IdFichaModelo(origen: .inventario, id: id).valido, "Aceptado: \(id)")
        }
    }

    // MARK: restauración

    @Test("La instantánea conserva las fichas abiertas")
    func idaYVuelta() throws {
        let original = EstadoRestauracion(fichas: [
            IdFichaModelo(origen: .inventario, id: "inkling-2-mini"),
            IdFichaModelo(origen: .hf, id: "qwen3.5-0.8b", referencia: "Qwen/Qwen3.5-0.8B")
        ])
        let datos = try #require(original.codificada())
        let restaurado = EstadoRestauracion.decodificar(datos)
        #expect(restaurado == original)
        #expect(restaurado.fichas.count == 2)
    }

    @Test("Al decodificar se descartan fichas duplicadas y no válidas")
    func saneamiento() throws {
        let sucia = EstadoRestauracion(fichas: [
            IdFichaModelo(origen: .inventario, id: "uno"),
            IdFichaModelo(origen: .inventario, id: "uno"),
            IdFichaModelo(origen: .inventario, id: "MAYUSCULAS"),
            IdFichaModelo(origen: .hf, id: "dos")
        ])
        let datos = try #require(sucia.codificada())
        let limpia = EstadoRestauracion.decodificar(datos)
        #expect(limpia.fichas.map(\.claveVentana) == ["inventario://uno", "hf://dos"])
    }

    private func suite() -> UserDefaults {
        DefaultsDePrueba.nuevo()
    }

    @Test("Abrir y cerrar fichas persiste la lista con la sesión")
    func persistencia() throws {
        let defaults = suite()

        let restauracion = RestauracionBrida(defaults: defaults)
        let gestor = GestorVentanasFicha(restauracion: restauracion)
        let a = IdFichaModelo(origen: .inventario, id: "inkling-2-mini")
        let b = IdFichaModelo(origen: .civitai, id: "qwen3.5-0.8b")

        gestor.abrir(a)
        gestor.abrir(b)
        #expect(gestor.abiertas == [a, b])
        #expect(gestor.solicitud == b)

        let otro = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
        otro.restaurar()
        #expect(otro.abiertas == [a, b])

        gestor.cerrar(a)
        let tercero = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
        tercero.restaurar()
        #expect(tercero.abiertas == [b])
    }

    @Test("La restauración ignora una ficha no válida")
    func restauracionSaneada() throws {
        let defaults = suite()

        let sucia = EstadoRestauracion(fichas: [
            IdFichaModelo(origen: .inventario, id: "MAYUSCULAS"),
            IdFichaModelo(origen: .inventario, id: "valida")
        ])
        defaults.set(sucia.codificada(), forKey: EstadoRestauracion.clave)
        let gestor = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
        gestor.restaurar()
        #expect(gestor.abiertas == [IdFichaModelo(origen: .inventario, id: "valida")])
    }

    // MARK: reapertura

    /// `cerrar` dejaba `solicitud` con el id de la ficha cerrada; al reabrirla el
    /// valor no cambia y el `.onChange` de AbridorVentanasFicha no dispara
    /// `openWindow`: botón muerto.
    @Test("Cerrar y volver a abrir la misma ficha re-dispara la solicitud de ventana")
    func reAperturaTrasCerrar() throws {
        let defaults = suite()
        let gestor = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
        let a = IdFichaModelo(origen: .inventario, id: "inkling-2-mini")

        // Réplica del AbridorVentanasFicha: solo pide ventana cuando `solicitud`
        // CAMBIA a un id no nulo; con el mismo valor `.onChange` no se dispara.
        var observada: IdFichaModelo?
        var ventanasPedidas: [IdFichaModelo] = []
        func observar() {
            if gestor.solicitud != observada, let nueva = gestor.solicitud {
                ventanasPedidas.append(nueva)
            }
            observada = gestor.solicitud
        }

        observar()
        gestor.abrir(a)
        observar()
        #expect(ventanasPedidas == [a], "la primera apertura debe pedir la ventana")

        // «Cerrar» en la ventana: dismiss() + gestor.cerrar(id), como VentanaFicha.
        gestor.cerrar(a)
        observar()
        #expect(gestor.abiertas.isEmpty)

        // Reabrir la misma ficha debe volver a pedir la ventana.
        gestor.abrir(a)
        observar()
        #expect(ventanasPedidas == [a, a], "la ficha 360 no se reabre tras «Cerrar»")

        // Varios ciclos seguidos: cada «Cerrar» + reapertura pide su ventana.
        for _ in 1...3 {
            gestor.cerrar(a)
            observar()
            gestor.abrir(a)
            observar()
        }
        #expect(ventanasPedidas.count == 5)
        #expect(gestor.abiertas == [a])
    }

    /// El arreglo solo limpia la solicitud de la ficha cerrada: cerrar una ficha
    /// no debe cancelar la solicitud pendiente de otra.
    @Test("Cerrar una ficha no cancela la solicitud de otra ficha")
    func cerrarUnaNoCancelaOtra() throws {
        let defaults = suite()
        let gestor = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
        let a = IdFichaModelo(origen: .inventario, id: "inkling-2-mini")
        let b = IdFichaModelo(origen: .inventario, id: "qwen3.5-0.8b")

        gestor.abrir(a)
        gestor.abrir(b)
        #expect(gestor.solicitud == b)

        gestor.cerrar(a)
        #expect(gestor.solicitud == b, "cerrar «a» no debe cancelar la solicitud de «b»")
        #expect(gestor.abiertas == [b])
    }

    // MARK: enrutado

    @Test("brida://modelo/<id> abre la ficha concreta, no solo Inventario")
    func enrutadoAFicha() throws {
        let defaults = suite()

        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        let gestor = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))

        EnlaceBridaEnrutador.enrutar(
            "brida://modelo/inkling-2-mini", estado: estado, panel: panel, gestor: gestor)

        #expect(estado.seccion == Seccion.inventario)
        #expect(gestor.abiertas == [IdFichaModelo(origen: .inventario, id: "inkling-2-mini")])
        #expect(gestor.solicitud?.id == "inkling-2-mini")
        #expect(!panel.abierto)
    }

    @Test("Un enlace rechazado no abre ninguna ficha")
    func enrutadoRechazado() throws {
        let defaults = suite()

        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        let gestor = GestorVentanasFicha(restauracion: RestauracionBrida(defaults: defaults))
        let seccionInicial = estado.seccion

        EnlaceBridaEnrutador.enrutar(
            "brida://modelo/MAYUSCULAS", estado: estado, panel: panel, gestor: gestor)
        #expect(gestor.abiertas.isEmpty)
        #expect(estado.seccion == seccionInicial)
    }

    @Test("Los enlaces de sección y búsqueda siguen funcionando sin gestor")
    func compatibilidad() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar("brida://seccion/hf", estado: estado, panel: panel)
        #expect(estado.seccion == Seccion.todasPorId["hf"])
        EnlaceBridaEnrutador.enrutar("brida://buscar?q=qwen", estado: estado, panel: panel)
        #expect(panel.consulta == "qwen")
        #expect(panel.abierto)
    }
}
