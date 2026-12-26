//
//  TecladoFilasTests.swift — geometría del recorrido por teclado
//
//  El foco real (Tab, flechas, Return y Escape) se prueba en la interfaz con
//  `TecladoFilasUITests`. Aquí se fija la regla pura que decide a qué fila se
//  mueve el foco: listas de una columna y rejillas de la Galería.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Navegación por teclado entre filas", .estadoDePruebaPropio)
struct TecladoFilasTests {

    @Test("La captura usa un único argumento para enfocar Inventario, Galería y Descargas")
    func argumentoDeFocoDeCaptura() {
        let actual = ["Brida", "--seccion=inventario", "--enfocar-fila=primera"]
        #expect(ArgumentosCaptura.filaEnfocada(en: actual) == "primera")
        #expect(ArgumentosCaptura.enfocarPrimeraFila(en: actual))

        // Compatibilidad con capturas antiguas que todavía pasan --foco-fila.
        let anterior = ["Brida", "--seccion=descargas", "--foco-fila=primera"]
        #expect(ArgumentosCaptura.filaEnfocada(en: anterior) == "primera")
        #expect(ArgumentosCaptura.enfocarPrimeraFila(en: anterior))
    }

    @Test("En una lista, arriba y abajo mueven una fila y en los extremos no hay destino")
    func listaVertical() {
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 0, total: 5, columnas: 1, direccion: .abajo) == 1)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 3, total: 5, columnas: 1, direccion: .abajo) == 4)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 4, total: 5, columnas: 1, direccion: .abajo) == nil)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 1, total: 5, columnas: 1, direccion: .arriba) == 0)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 0, total: 5, columnas: 1, direccion: .arriba) == nil)
    }

    @Test("En la lista, izquierda y derecha no cambian de fila")
    func listaIgnoraHorizontal() {
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 2, total: 5, columnas: 1, direccion: .derecha) == nil)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 2, total: 5, columnas: 1, direccion: .izquierda) == nil)
    }

    @Test("El índice precalculado mueve el foco sin buscar el id en la lista")
    func indicePrecalculado() {
        let ids = ["fila-1", "fila-2", "fila-3"]
        let indicePorID = ["fila-1": 0, "fila-2": 1, "fila-3": 2]
        #expect(NavegacionFilasBrida.indiceDestino(desde: "fila-2", ids: ids,
                                                    indicesPorID: indicePorID, columnas: 1,
                                                    direccion: .abajo) == 2)
    }

    @Test("En la rejilla, las flechas verticales saltan una fila de columnas")
    func rejillaVertical() {
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 1, total: 10, columnas: 4, direccion: .abajo) == 5)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 5, total: 10, columnas: 4, direccion: .arriba) == 1)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 9, total: 10, columnas: 4, direccion: .abajo) == nil)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 2, total: 10, columnas: 4, direccion: .arriba) == nil)
    }

    @Test("En la rejilla, izquierda y derecha recorren la misma fila y no saltan de línea")
    func rejillaHorizontal() {
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 1, total: 10, columnas: 4, direccion: .derecha) == 2)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 2, total: 10, columnas: 4, direccion: .izquierda) == 1)
        // Borde derecho e izquierdo de la fila: el foco se queda.
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 3, total: 10, columnas: 4, direccion: .derecha) == nil)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 4, total: 10, columnas: 4, direccion: .izquierda) == nil)
        // Última fila incompleta: no hay destino más allá del último elemento.
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 8, total: 10, columnas: 4, direccion: .derecha) == 9)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 9, total: 10, columnas: 4, direccion: .derecha) == nil)
    }

    @Test("Una sola fila es un recorrido válido y sin destinos")
    func unaSolaFila() {
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 0, total: 1, columnas: 1, direccion: .abajo) == nil)
        #expect(NavegacionFilasBrida.indiceSiguiente(desde: 0, total: 0, columnas: 1, direccion: .abajo) == nil)
    }

    @Test("Sin foco, la primera flecha entra por la fila 1 (no salta a la 2)")
    func entradaSinFoco() {
        let ids = ["fila-1", "fila-2", "fila-3"]
        #expect(NavegacionFilasBrida.indiceDestino(desde: nil, ids: ids, columnas: 1,
                                                  direccion: .abajo) == 0)
        #expect(NavegacionFilasBrida.indiceDestino(desde: nil, ids: ids, columnas: 1,
                                                  direccion: .arriba) == 0)
        #expect(NavegacionFilasBrida.indiceDestino(desde: nil, ids: ids, columnas: 4,
                                                  direccion: .derecha) == 0)
        #expect(NavegacionFilasBrida.indiceDestino(desde: "", ids: ids, columnas: 1,
                                                  direccion: .abajo) == 0)
        #expect(NavegacionFilasBrida.indiceDestino(desde: nil, ids: [], columnas: 1,
                                                  direccion: .abajo) == nil)
        // Con foco real, la geometría sigue mandando.
        #expect(NavegacionFilasBrida.indiceDestino(desde: "fila-1", ids: ids, columnas: 1,
                                                  direccion: .abajo) == 1)
    }

    @Test("Las columnas de la rejilla adaptable salen del ancho disponible")
    func columnasAdaptables() {
        #expect(NavegacionFilasBrida.columnas(ancho: 0, minimo: 210, espacio: 16) == 1)
        #expect(NavegacionFilasBrida.columnas(ancho: 210, minimo: 210, espacio: 16) == 1)
        #expect(NavegacionFilasBrida.columnas(ancho: 226 + 210, minimo: 210, espacio: 16) == 2)
        #expect(NavegacionFilasBrida.columnas(ancho: 1100, minimo: 210, espacio: 16) == 4)
        #expect(NavegacionFilasBrida.columnas(ancho: 1440, minimo: 210, espacio: 16) == 6)
    }

    @Test("El desplazador guarda la petición hasta que el scroll lo registra")
    @MainActor
    func desplazadorPendiente() {
        let desplazador = DesplazadorFocoFilasBrida()
        var recibidas: [String] = []
        desplazador.desplazar("fila-7")
        #expect(recibidas.isEmpty)
        desplazador.registrar { id, _ in recibidas.append(id) }
        #expect(recibidas == ["fila-7"], "La petición anterior se aplica al registrar el scroll")
        desplazador.desplazar("fila-8")
        #expect(recibidas == ["fila-7", "fila-8"])
    }

    @Test("Una ráfaga de flechas a filas sin crear pide un solo scroll en vuelo")
    @MainActor
    func desplazamientoEnVueloNoSeEncola() {
        let desplazador = DesplazadorFocoFilasBrida()
        var pedidos = 0
        desplazador.registrar { _, _ in pedidos += 1 }
        // Doce flechas en menos de la guarda (400 ms): cada una vería la fila sin crear.
        for indice in 0..<12 {
            desplazador.desplazar("fila-\(indice)")
        }
        #expect(pedidos == 1, "Sin la guarda en vuelo, cada flecha encolaría otro scroll (\(pedidos) pedidos)")
    }
}
