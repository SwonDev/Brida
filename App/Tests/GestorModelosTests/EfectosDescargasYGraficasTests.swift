//
//  EfectosDescargasYGraficasTests — Descargas, Inicio, gráfica y fila HF
//
//  Comprueban las decisiones puras y los enganches mínimos: la celebración
//  exige confirmación terminal, el estado térmico es cualitativo, el punto
//  nuevo se revela una vez y la flecha no crea acciones nuevas.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Progreso pixel y confirmación única", .estadoDePruebaPropio)
struct DescargasEfectosTests {
    private func descarga(estado: String, verificado: Bool, conArchivos: Bool = true) throws -> Descarga {
        let archivos = conArchivos
            ? ",\"archivos\":[{\"nombre\":\"archivo.bin\",\"bytes_total\":1,\"bytes_hechos\":1,\"trozo_bytes\":1,\"reanudable\":false,\"transferencia\":\"rangos\",\"sha256_esperado\":\"abc\",\"sha256_verificado\":\(verificado)}]"
            : ""
        let json = "{\"id\":\"trabajo-1\",\"estado\":\"\(estado)\"\(archivos)}"
        return try JSONDecoder().decode(Descarga.self, from: Data(json.utf8))
    }

    @Test("Veinte celdas: el porcentaje numérico sigue mandando")
    func celdas() {
        #expect(BarraProgreso.celdas >= 16 && BarraProgreso.celdas <= 24)
    }

    @Test("Solo se celebra instalación terminal y verificada")
    func confirmacion() throws {
        #expect(EstadoDescarga.instalacionVerificada(
            try descarga(estado: "hecho", verificado: true)))
        #expect(!EstadoDescarga.instalacionVerificada(
            try descarga(estado: "hecho", verificado: false)))
        #expect(!EstadoDescarga.instalacionVerificada(
            try descarga(estado: "hecho", verificado: true, conArchivos: false)))
        #expect(!EstadoDescarga.instalacionVerificada(
            try descarga(estado: "descargando", verificado: true)))
    }

    @Test("Confeti: diez piezas fijas y un estallido de reloj que termina")
    func confeti() {
        #expect(ConfetiInicio.cuadrados.count == 10)
        #expect(Set(ConfetiInicio.cuadrados.map { "\($0.x),\($0.y),\($0.lado)" }).count == 10)
        let inicio = Date(timeIntervalSince1970: 1_000)
        #expect(ConfetiInicio.avance(desde: inicio, ahora: inicio) == 0)
        #expect(ConfetiInicio.avance(desde: inicio, ahora: inicio.addingTimeInterval(ConfetiInicio.duracion / 2)) > 0.4)
        #expect(ConfetiInicio.avance(desde: inicio, ahora: inicio.addingTimeInterval(ConfetiInicio.duracion)) == 1)
        #expect(ConfetiInicio.avance(desde: inicio, ahora: inicio.addingTimeInterval(60)) == 1)
    }

    @Test("Fuera de la ventana del estallido no se pinta ni una pieza")
    func sinDisparoSinPiezas() {
        // Regresión: el lienzo se dibujaba siempre y sus diez cuadrados
        // quedaban quietos encima de los bloques de la barra. Ahora el reloj
        // manda: antes del disparo y pasada la ventana, cero piezas.
        let inicio = Date(timeIntervalSince1970: 2_000)
        #expect(ConfetiInicio.piezas(desde: inicio.addingTimeInterval(-1), ahora: inicio,
                                 reduceMovimiento: false).isEmpty)
        let primeras = ConfetiInicio.piezas(desde: inicio, ahora: inicio, reduceMovimiento: false)
        #expect(primeras.count == ConfetiInicio.cuadrados.count)
        #expect(primeras.allSatisfy { $0.opacidad == 1 })
        #expect(ConfetiInicio.piezas(desde: inicio, ahora: inicio.addingTimeInterval(ConfetiInicio.duracion),
                                 reduceMovimiento: false).isEmpty)
        #expect(ConfetiInicio.piezas(desde: inicio, ahora: inicio.addingTimeInterval(30),
                                 reduceMovimiento: false).isEmpty)
        // Con Reducir movimiento tampoco hay partículas.
        #expect(ConfetiInicio.piezas(desde: inicio, ahora: inicio, reduceMovimiento: true).isEmpty)
        // A mitad del estallido quedan las diez, cada vez más transparentes.
        let mitad = ConfetiInicio.piezas(desde: inicio,
                                     ahora: inicio.addingTimeInterval(ConfetiInicio.duracion / 2),
                                     reduceMovimiento: false)
        #expect(mitad.count == ConfetiInicio.cuadrados.count)
        #expect(mitad.allSatisfy { $0.opacidad < 1 })
    }

    @Test("Solo celebra el tránsito a verificado, nunca al abrir la fila")
    func celebracionSoloEnTransito() {
        let registro = Celebraciones()
        // Un trabajo ya verificado al que se llega por primera vez no celebra:
        // abrir, refrescar o reconstruir la fila no repite la fiesta.
        #expect(!registro.debeCelebrar(clave: "a", verificado: true))
        #expect(!registro.debeCelebrar(clave: "a", verificado: true))
        // El tránsito real sí, y una única vez.
        #expect(!registro.debeCelebrar(clave: "b", verificado: false))
        #expect(registro.debeCelebrar(clave: "b", verificado: true))
        #expect(!registro.debeCelebrar(clave: "b", verificado: true))
        // Un trabajo que falla y luego se rehace no celebra dos veces.
        #expect(!registro.debeCelebrar(clave: "c", verificado: false))
        #expect(registro.debeCelebrar(clave: "c", verificado: true))
        #expect(!registro.debeCelebrar(clave: "c", verificado: true))
    }
}

@Suite("Capacidad y estado térmico", .estadoDePruebaPropio)
struct InicioTests {
    @Test("Etiquetas cualitativas, sin grados ni temperatura de motor")
    func termico() {
        #expect(EstadoTermicoEfectos.desde(.nominal) == .nominal)
        #expect(EstadoTermicoEfectos.desde(.fair).etiqueta == "Elevado")
        #expect(EstadoTermicoEfectos.desde(.serious).etiqueta == "Alto")
        #expect(EstadoTermicoEfectos.desde(.critical).etiqueta == "Crítico")
        #expect(EstadoTermicoEfectos.sinDato.etiqueta == "Sin dato")
        #expect(EstadoTermicoEfectos.fair.texto.contains("Estado térmico del sistema"))
        for estado in EstadoTermicoEfectos.allCases {
            #expect(!estado.etiqueta.contains("°"))
        }
    }

    @Test("Sin sondeo nuevo: solo la notificación de cambio térmico")
    func sinSondeo() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let texto = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Visual/Efectos/EstadoTermicoEfectos.swift"), encoding: .utf8)
        #expect(texto.contains("thermalStateDidChangeNotification"))
        #expect(!texto.contains("Timer"))
        #expect(!texto.contains("import IOKit"))
        #expect(!texto.contains("IORegistry"))
    }
}

@Suite("Punto nuevo y flecha de abrir", .estadoDePruebaPropio)
struct GraficaYFilaTests {
    @Test("El mismo punto no se revela dos veces")
    func puntoUnico() {
        let estado = EstadoReveladoGrafica()
        #expect(estado.esNuevo("motor|1024"))
        #expect(!estado.esNuevo("motor|1024"))
        #expect(estado.esNuevo("motor|2048"))
        #expect(MovimientoBrida.estandar <= 0.20)
    }

    @Test("La flecha aparece por hover o foco, sin crear acciones")
    func flecha() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fila = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/ExploradorHFResultados.swift"), encoding: .utf8)
        #expect(fila.contains("FlechaAbrir(visible: encima || enfocada)"))
        #expect(fila.contains(".onHover"))
        #expect(fila.contains(".focused($focoResultado, equals: item.id)"))
        #expect(fila.contains("Button(action: abrir)"))
        let curvas = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/VistaMotores+Curvas.swift"), encoding: .utf8)
        #expect(curvas.contains("reveladoPunto"))
        #expect(curvas.contains("puntoNuevo"))
        #expect(curvas.contains("EstadoReveladoGrafica"))
    }
}
