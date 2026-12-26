//
//  CatalogoMicrointeraccionesTests.swift — cada entrada del catálogo tiene
//  archivo, disparador, duración y variante con Reduce Motion, y ninguna
//  retrasa la acción. La prueba lee el código real de cada archivo citado en
//  DESIGN.md para que el catálogo no se separe de la implementación.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Catálogo de microinteracciones", .estadoDePruebaPropio)
struct CatalogoMicrointeraccionesTests {
    static var raiz: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
    }

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    /// Filas, tarjetas y botones: hover rápido y pulsación 0,98 con tokens.
    @Test("Hover y pulsación usan los tokens de MovimientoBrida")
    func hoverYPulsacion() throws {
        let mover = try fuente("Visual/MovimientoBrida.swift")
        // El botón del armazón: escala 0,98, rápido al pulsar, estándar al soltar.
        #expect(mover.contains("pulsado && !reducir ? MovimientoBrida.escalaPulsacion : 1"))
        #expect(mover.contains("MovimientoBrida.movimiento(pulsado ? .rapido : .estandar, reducir: reducir)"))
        let boton = try fuente("Visual/ComponentesBrida.swift")
        #expect(boton.contains(".pulsacionBrida(configuration.isPressed && activo)"))
    }

    /// Indicador del selector: geometría compartida con el token estándar.
    @Test("El indicador del selector se desplaza con geometría compartida y 0,20 s")
    func indicadorSelector() throws {
        let controles = try fuente("Visual/AjustesFondo.swift")
        #expect(controles.contains("matchedGeometryEffect(id: \"indicador\""))
        #expect(controles.contains("MovimientoBrida.movimiento(.estandar, reducir: reducir)"))
        // Con Reducir movimiento no es fuente de geometría: el cambio es seco.
        #expect(controles.contains("isSource: animarIndicador"))
    }

    /// Aparición escalonada de resultados: máximo 8, 30 ms, solo al llegar datos.
    @Test("La aparición escalonada no se repite y nunca pasa de 8 elementos")
    func escalonado() {
        #expect(GaleriaCivitai.pasoEscalonado == 0.03)
        #expect(GaleriaCivitai.maxEscalonadas == 8)
        // Solo las 8 primeras de un lote recién llegado.
        let llegada = Date()
        #expect(GaleriaCivitai.retraso(indice: 0, inicioLote: 0, llegada: llegada, ahora: llegada) == 0)
        #expect(GaleriaCivitai.retraso(indice: 7, inicioLote: 0, llegada: llegada, ahora: llegada)
                == 7 * 0.03)
        #expect(GaleriaCivitai.retraso(indice: 8, inicioLote: 0, llegada: llegada, ahora: llegada) == nil)
        // Pasada la ventana de llegada, nada se escalona (al volver a la vista, no).
        let tarde = llegada.addingTimeInterval(GaleriaCivitai.ventanaLlegada + 1)
        #expect(GaleriaCivitai.retraso(indice: 1, inicioLote: 0, llegada: llegada, ahora: tarde) == nil)
        // Una respuesta nueva se anima; una ya animada, no.
        #expect(GaleriaCivitai.esNueva(capturado: "b", ultima: "a"))
        #expect(!GaleriaCivitai.esNueva(capturado: "a", ultima: "a"))
    }

    /// Entrada y salida de la transición tarjeta → ficha: 0,28/0,16 s y sin
    /// animación con Reduce Motion.
    @Test("Tarjeta → ficha: entrada 0,28 s, salida 0,16 s, nada con Reduce Motion")
    func transicionFicha() {
        #expect(TransicionTarjetaFicha.animacion(abierta: true, reducir: false)
                == MovimientoBrida.muelle(.entrada))
        #expect(TransicionTarjetaFicha.animacion(abierta: false, reducir: false)
                == MovimientoBrida.muelle(.salida))
        #expect(TransicionTarjetaFicha.animacion(abierta: true, reducir: true)
                == MovimientoBrida.fundido(.rapido, reducir: true))
    }

    /// Hojas y avisos: entrada 0,28 s y salida 0,16 s vía el token de la
    /// presentación; con Reduce Motion, identidad.
    @Test("Hojas y avisos usan transición de opacidad y respetan Reduce Motion")
    func hojasYAvisos() throws {
        let superposiciones = try fuente("Visual/SuperposicionesBrida.swift")
        #expect(superposiciones.contains("reducirMovimiento ? .identity : .opacity"))
        #expect(superposiciones.contains("superposiciones.capas.isEmpty ? .salida : .estandar"))
    }

    /// Progreso: la anchura se interpola con el token estándar solo al cambiar
    /// el valor; con Reduce Motion, inmediato.
    @Test("La barra de capacidad interpola su valor con el token estándar")
    func progreso() throws {
        let piezas = try fuente("Visual/PiezasComunes.swift")
        #expect(piezas.contains(".animation(MovimientoBrida.movimiento(.estandar, reducir: reducir)"))
        #expect(piezas.contains("value: acotada"))
    }

    /// Insignia de estado: el texto y el color cambian juntos; no solo el color.
    @Test("La insignia de estado acompaña siempre el color con texto")
    func insignia() throws {
        let piezas = try fuente("Visual/ComponentesBrida.swift")
        #expect(piezas.contains("Text(texto).font(Estilo.mono(11)).foregroundStyle(color)"))
        #expect(piezas.contains(".accessibilityElement(children: .combine)"))
    }

    /// «Copiado» aparece y desaparece con los tokens de entrada y salida.
    @Test("Copiar muestra «Copiado» con entrada y salida, sin mover el contenido")
    func copiado() throws {
        let ficha = try fuente("FichaCivitai.swift")
        #expect(ficha.contains("Text(copiado ? TextosZona02a.t(\"zona02a.fichacivitaiswift.012\") : titulo)"))
        #expect(ficha.contains("MovimientoBrida.muelle(.rapido)"))
        #expect(ficha.contains("MovimientoBrida.muelle(.salida)"))
    }

    /// Esqueletos: la única animación en bucle permitida, y desaparece con
    /// Reducir movimiento.
    @Test("La pulsación del esqueleto solo late mientras carga y no con Reduce Motion")
    func esqueleto() {
        #expect(PulsoEsqueleto.late(activo: true, reducirMovimiento: false))
        #expect(!PulsoEsqueleto.late(activo: true, reducirMovimiento: true))
        #expect(!PulsoEsqueleto.late(activo: false, reducirMovimiento: false))
        // Medio ciclo de cuatro entradas.
        #expect(abs(PulsoEsqueleto.semiciclo - MovimientoBrida.Token.entrada.duracion * 4) < 0.0001)
    }

    /// El catálogo tiene las nueve entradas del requisito y cada una cita el
    /// archivo que la implementa. Se comprueba contra las fuentes reales, que
    /// son la única prueba que el árbol compartido conserva.
    @Test("Las nueve microinteracciones del requisito tienen archivo y prueba")
    func nueveEntradas() throws {
        struct Entrada { let nombre: String; let archivo: String; let marca: String }
        let catalogo: [Entrada] = [
            .init(nombre: "hover y pulsación", archivo: "Visual/MovimientoBrida.swift",
                  marca: "escalaPulsacion"),
            .init(nombre: "indicador del selector", archivo: "Visual/AjustesFondo.swift",
                  marca: "matchedGeometryEffect(id: \"indicador\""),
            .init(nombre: "resultados escalonados", archivo: "GaleriaCivitai.swift",
                  marca: "pasoEscalonado"),
            .init(nombre: "tarjeta → ficha", archivo: "TransicionTarjetaFicha.swift",
                  marca: "MovimientoBrida.muelle(abierta ? .entrada : .salida)"),
            .init(nombre: "hojas y avisos", archivo: "Visual/SuperposicionesBrida.swift",
                  marca: "superposiciones.capas.isEmpty ? .salida : .estandar"),
            .init(nombre: "progreso interpolado", archivo: "Visual/PiezasComunes.swift",
                  marca: "value: acotada"),
            .init(nombre: "insignia de estado", archivo: "Visual/ComponentesBrida.swift",
                  marca: "Text(texto).font(Estilo.mono(11))"),
            .init(nombre: "copiar", archivo: "FichaCivitai.swift", marca: "Text(copiado ? TextosZona02a.t(\"zona02a.fichacivitaiswift.012\")"),
            .init(nombre: "esqueletos", archivo: "Visual/EsqueletosBrida.swift",
                  marca: "PulsoEsqueleto.semiciclo"),
        ]
        #expect(catalogo.count == 9)
        for entrada in catalogo {
            let texto = try fuente(entrada.archivo)
            #expect(texto.contains(entrada.marca),
                    "«\(entrada.nombre)»: \(entrada.archivo) no contiene «\(entrada.marca)»")
        }
    }
}
