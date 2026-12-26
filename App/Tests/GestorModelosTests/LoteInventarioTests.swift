//
//  LoteInventarioTests.swift — facetas, selección y orquestación del lote del Inventario
//
//  Pruebas puras (facetas, tramos de tamaño, selección, recuentos) y del orquestador con un
//  motor falso: no se lanza ningún comando ni se toca disco ni el backend real.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private let gib: Int64 = 1_073_741_824

private func fila(_ id: String, claves: [String?] = ["texto"], motor: String? = "mlx",
                  activo: Bool = false, bytes: Int64? = 2 * gib,
                  origen: String? = "huggingface") -> DatosFiltroFila {
    DatosFiltroFila(id: id, nombre: id, claves: claves, motor: motor, estado: activo ? .activo : .ocioso,
                    bytesEnDisco: bytes, origen: origen)
}

@Suite("Facetas del Inventario", .estadoDePruebaPropio)
struct FacetasInventarioTests {
    @Test func sinValoresAceptanTodasLasFilas() {
        #expect(FacetasInventario().coincide(fila("a")))
        #expect(FacetasInventario().estaVacio)
    }

    @Test func valoresDeUnaMismaFaceta_secombinanConO() {
        var facetas = FacetasInventario()
        facetas.alternar(.modalidad("texto"))
        facetas.alternar(.modalidad("imagen"))
        #expect(facetas.coincide(fila("a", claves: ["imagen"])))
        #expect(facetas.coincide(fila("b", claves: ["texto"])))
        #expect(!facetas.coincide(fila("c", claves: ["musica"])))
    }

    @Test func facetasDistintas_secombinanConY() {
        var facetas = FacetasInventario()
        facetas.alternar(.modalidad("texto"))
        facetas.alternar(.motor("mlx"))
        #expect(facetas.coincide(fila("a", claves: ["texto"], motor: "mlx")))
        #expect(!facetas.coincide(fila("b", claves: ["texto"], motor: "llama.cpp")))
        #expect(!facetas.coincide(fila("c", claves: ["imagen"], motor: "mlx")))
    }

    @Test func motorVacioSignificaSinMotor() {
        var facetas = FacetasInventario()
        facetas.alternar(.motor(""))
        #expect(facetas.coincide(fila("a", motor: nil)))
        #expect(!facetas.coincide(fila("b", motor: "mlx")))
    }

    @Test func estadoActivoYOciosoSeExcluyen() {
        var activos = FacetasInventario()
        activos.alternar(.estado(.activo))
        #expect(activos.coincide(fila("a", activo: true)))
        #expect(!activos.coincide(fila("b", activo: false)))
    }

    @Test func tamanoSeReparteEnTramos() {
        #expect(TamanoFacetaInventario.de(bytes: nil) == .sinDato)
        #expect(TamanoFacetaInventario.de(bytes: 0) == .sinDato)
        #expect(TamanoFacetaInventario.de(bytes: gib - 1) == .hastaUnGib)
        #expect(TamanoFacetaInventario.de(bytes: gib) == .unoACincoGib)
        #expect(TamanoFacetaInventario.de(bytes: 5 * gib) == .cincoAVeinteGib)
        #expect(TamanoFacetaInventario.de(bytes: 20 * gib) == .masDeVeinteGib)
    }

    @Test func origenSaleSoloDeLaProcedenciaDeclarada() {
        // El contrato real de `actualizaciones` publica «huggingface»; «hf» solo por
        // compatibilidad.
        #expect(OrigenFacetaInventario.de(origen: "huggingface") == .huggingFace)
        #expect(OrigenFacetaInventario.de(origen: "hf") == .huggingFace)
        #expect(OrigenFacetaInventario.de(origen: "civitai") == .civitai)
        #expect(OrigenFacetaInventario.de(origen: nil) == .sinDato)
        #expect(OrigenFacetaInventario.de(origen: "otro") == .sinDato)
    }

    @Test func elFixtureRealDeB18ClasificaTodaLaProcedencia() throws {
        let respuesta = try Fixture.decodificar(RespuestaActualizaciones.self, "muestra_actualizaciones")
        #expect(respuesta.modelos.count == 10)
        let conteo = Dictionary(grouping: respuesta.modelos) { modelo in
            OrigenFacetaInventario.de(origen: modelo.origen)
        }.mapValues(\.count)
        #expect(conteo[.huggingFace] == 6)
        #expect(conteo[.civitai] == 2)
        #expect(conteo[.sinDato] == 2)
        let primero = try #require(respuesta.modelos.first)
        #expect(primero.origen == "huggingface")
        let datos = DatosFiltroFila(id: primero.id, nombre: primero.nombre, claves: [],
                                    motor: nil, estado: .ocioso, bytesEnDisco: nil,
                                    origen: primero.origen)
        #expect(datos.valoresFaceta.contains(.origen(.huggingFace)))
        #expect(!datos.valoresFaceta.contains(.origen(.sinDato)))
        var facetas = FacetasInventario()
        facetas.alternar(.origen(.huggingFace))
        #expect(facetas.coincide(datos))
    }

    @Test func alternarAñadeYQuitaYLimpiar() {
        var facetas = FacetasInventario()
        facetas.alternar(.estado(.ocioso))
        #expect(facetas.elegido(.estado(.ocioso)))
        facetas.alternar(.estado(.ocioso))
        #expect(facetas.estaVacio)
        facetas.alternar(.origen(.civitai))
        facetas.alternar(.tamano(.hastaUnGib))
        facetas.limpiar()
        #expect(facetas.activos == 0)
    }

    @Test func persistenComoJSONSinPerderValores() throws {
        var facetas = FacetasInventario()
        facetas.alternar(.modalidad("texto"))
        facetas.alternar(.motor("mlx"))
        facetas.alternar(.origen(.huggingFace))
        let datos = try JSONEncoder().encode(facetas)
        let leidas = try JSONDecoder().decode(FacetasInventario.self, from: datos)
        #expect(leidas == facetas)
    }

    @Test func valoresDeFacetaDeUnaFilaSinRepetir() {
        let valores = fila("a", claves: ["texto", "texto", nil]).valoresFaceta
        #expect(valores.count == Set(valores).count)
        #expect(valores.contains(.modalidad("texto")))
        #expect(valores.contains(.motor("mlx")))
        #expect(valores.contains(.estado(.ocioso)))
    }
}

@Suite("Selección del lote", .estadoDePruebaPropio)
struct SeleccionInventarioTests {
    @Test func conciliarQuitaLosModelosQueYaNoExisten() {
        let conciliada = SeleccionInventario.conciliar(["a", "b", "c"], existentes: ["b", "c", "d"])
        #expect(conciliada == ["b", "c"])
    }

    @Test func ocultosCuentanSeleccionFueraDelFiltro() {
        #expect(SeleccionInventario.ocultosPorFiltro(["a", "b", "c"], visibles: ["b"]) == 2)
        #expect(SeleccionInventario.ocultosPorFiltro(["a"], visibles: ["a", "z"]) == 0)
    }
}

@Suite("Recuento por elemento", .estadoDePruebaPropio)
struct RecuentoLoteTests {
    @Test func cuentaCadaDesenlaceSinMezclarlos() {
        let elemento = { (id: String) in ElementoLote(id: id, nombre: id) }
        let resultados = [
            ResultadoElementoLote(elemento: elemento("a"), estado: .correcto, detalle: ""),
            ResultadoElementoLote(elemento: elemento("b"), estado: .fallido, detalle: ""),
            ResultadoElementoLote(elemento: elemento("c"), estado: .omitido, detalle: ""),
            ResultadoElementoLote(elemento: elemento("d"), estado: .cancelado, detalle: ""),
            ResultadoElementoLote(elemento: elemento("e"), estado: .pendiente, detalle: ""),
        ]
        let recuento = RecuentoLote(resultados)
        #expect(recuento == RecuentoLote(correctos: 1, fallidos: 1, omitidos: 1, canceladas: 1, pendientes: 1))
    }
}

/// Motor falso: registra cada llamada y devuelve el desenlace que la prueba fija.
@MainActor
private final class MotorLoteFalso: MotorLoteInventario {
    var bloqueados: Set<String> = []
    var fallan: Set<String> = []
    var preparados: [String] = []
    var ejecutados: [String] = []
    var marcas: [String: Bool] = [:]
    var interrupciones = 0
    var terminaciones = 0
    var bloqueos = 0
    var desbloqueos = 0
    /// Gancho que corre al ejecutar cada elemento; permite pedir la cancelación a mitad del lote.
    var alEjecutar: (@MainActor (String) async -> Void)?

    func preparar(_ operacion: OperacionLote, _ elemento: ElementoLote, destino: String?) async -> PreparacionLote {
        preparados.append(elemento.id)
        if bloqueados.contains(elemento.id) {
            return PreparacionLote(elemento: elemento, detalle: "", bloqueo: "Bloqueado: \(elemento.id)",
                                   huella: nil, accionFirmable: nil)
        }
        return PreparacionLote(elemento: elemento, detalle: "Efecto de \(elemento.id)", bloqueo: nil,
                               huella: "huella-\(elemento.id)", accionFirmable: "modelo.cargar")
    }

    func ejecutar(_ operacion: OperacionLote, _ preparacion: PreparacionLote,
                  confirmacion: ConfirmacionHumana?) async -> ResultadoElementoLote {
        let id = preparacion.elemento.id
        ejecutados.append(id)
        marcas[id] = confirmacion != nil
        await alEjecutar?(id)
        let estado: EstadoElementoLote = fallan.contains(id) ? .fallido : .correcto
        return ResultadoElementoLote(elemento: preparacion.elemento, estado: estado,
                                     detalle: estado == .fallido ? "Falló \(id)" : "Hecho \(id)")
    }

    func interrumpir() async { interrupciones += 1 }

    func terminar(_ operacion: OperacionLote) async { terminaciones += 1 }

    func bloquearGestion() { bloqueos += 1 }
    func desbloquearGestion() { desbloqueos += 1 }
}

@Suite("Orquestación del lote", .estadoDePruebaPropio)
@MainActor
struct LoteInventarioTests {
    private func elementos(_ ids: String...) -> [ElementoLote] {
        ids.map { ElementoLote(id: $0, nombre: "Modelo \($0)") }
    }

    @Test func prepararNoEjecutaNada() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.cargar, elementos: elementos("a", "b"), destino: nil)
        #expect(lote.fase == .lista(.cargar))
        #expect(lote.preparaciones.count == 2)
        #expect(motor.ejecutados.isEmpty)
        #expect(motor.terminaciones == 0)
    }

    @Test func ejecutaSoloLosNoBloqueadosYUnFalloNoDetieneLosDemas() async {
        let motor = MotorLoteFalso()
        motor.bloqueados = ["b"]
        motor.fallan = ["c"]
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.papelera, elementos: elementos("a", "b", "c"), destino: nil)
        await lote.confirmar(marcas: [:])

        #expect(motor.ejecutados == ["a", "c"])
        #expect(lote.resultados.map(\.estado) == [.correcto, .omitido, .fallido])
        #expect(lote.resultados[1].detalle == "Bloqueado: b")
        #expect(lote.recuento == RecuentoLote(correctos: 1, fallidos: 1, omitidos: 1, canceladas: 0, pendientes: 0))
        #expect(lote.fase == .terminado(.papelera))
        #expect(motor.terminaciones == 1)
    }

    @Test func laConfirmacionSeEntregaSoloALosElementosMarcados() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.cargar, elementos: elementos("a", "c"), destino: nil)
        let marca = ConfirmacionHumana.trasClicExplicito(accion: "modelo.cargar", huella: "huella-a")
        await lote.confirmar(marcas: ["a": marca])
        #expect(motor.marcas == ["a": true, "c": false])
    }

    @Test func cancelarEnMitadDelLoteDejaLosRestantesCancelados() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        motor.alEjecutar = { [unowned lote] id in
            if id == "a" { await lote.cancelar() }
        }
        await lote.preparar(.descargar, elementos: elementos("a", "b", "c"), destino: nil)
        await lote.confirmar(marcas: [:])

        #expect(motor.ejecutados == ["a"])
        #expect(motor.interrupciones == 1)
        #expect(lote.resultados.map(\.estado) == [.correcto, .cancelado, .cancelado])
        #expect(lote.recuento.canceladas == 2)
        #expect(lote.resultados[0].estado == .correcto)
    }

    @Test func elLoteOcupaLaGestionYPideLiberarlaAlTerminar() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.mover, elementos: elementos("a", "b"), destino: "/destino")
        #expect(motor.bloqueos == 1)
        #expect(motor.desbloqueos == 0)
        await lote.confirmar(marcas: [:])
        #expect(motor.desbloqueos == 1)
        #expect(lote.fase == .terminado(.mover))
    }

    @Test func cerrarLaPreparacionLiberaElCerrojo() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.cargar, elementos: elementos("a"), destino: nil)
        #expect(motor.bloqueos == 1)
        lote.cerrarPreparacion()
        #expect(motor.desbloqueos == 1)
        #expect(lote.fase == .inactivo)
    }

    @Test func descartarElResultadoVuelveALiberarElCerrojo() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.papelera, elementos: elementos("a"), destino: nil)
        await lote.confirmar(marcas: [:])
        lote.descartar()
        #expect(motor.desbloqueos >= 2)
        #expect(lote.fase == .inactivo)
    }

    @Test func prepararDuranteUnLoteEnMarchaSeIgnora() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.cargar, elementos: elementos("a"), destino: nil)
        await lote.preparar(.papelera, elementos: elementos("x", "y"), destino: nil)
        #expect(lote.fase == .lista(.cargar))
        #expect(lote.preparaciones.map(\.elemento.id) == ["a"])
    }

    @Test func confirmarYcerrarLaHojaNoPierdeLaOrden() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.cargar, elementos: elementos("a"), destino: nil)
        // Orden real de la hoja: el clic inicia la ejecución y la hoja se cierra acto seguido.
        let tarea = lote.iniciarConfirmacion(marcas: [:])
        lote.cerrarPreparacion()
        await tarea?.value
        #expect(motor.ejecutados == ["a"])
        #expect(lote.resultados.map(\.estado) == [.correcto])
        #expect(lote.fase == .terminado(.cargar))
    }

    @Test func cerrarPreparacionNoEjecuta() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.mover, elementos: elementos("a"), destino: "/destino")
        #expect(lote.operacionActual == .mover)
        lote.cerrarPreparacion()
        #expect(lote.fase == .inactivo)
        #expect(lote.preparaciones.isEmpty)
        #expect(motor.ejecutados.isEmpty)
    }

    @Test func descartarSoloCierraUnLoteTerminado() async {
        let motor = MotorLoteFalso()
        let lote = LoteInventario(motor: motor)
        await lote.preparar(.cargar, elementos: elementos("a"), destino: nil)
        lote.descartar()
        #expect(lote.fase == .lista(.cargar))
        await lote.confirmar(marcas: [:])
        lote.descartar()
        #expect(lote.fase == .inactivo)
        #expect(lote.resultados.isEmpty)
    }
}

@Suite("Pase del filtro y rendimiento", .estadoDePruebaPropio)
struct PaseFiltroTests {
    private func datos(_ id: String, nombre: String, motor: String? = "mlx",
                       origen: String = "huggingface", bytes: Int64? = 2 * gib) -> DatosFiltroFila {
        DatosFiltroFila(id: id, nombre: nombre, claves: ["texto"], motor: motor,
                        estado: .ocioso, bytesEnDisco: bytes, origen: origen)
    }

    @Test func elPaseConservaElOrdenYCombinaTextoYFacetas() {
        let filas = [
            datos("a", nombre: "Alfa", motor: "mlx"),
            datos("b", nombre: "Beta", motor: "llama.cpp", origen: "civitai"),
            datos("c", nombre: "Gamma", motor: "mlx", origen: "civitai"),
            datos("d", nombre: "Delta", motor: "mlx"),
        ]
        var facetas = FacetasInventario()
        facetas.alternar(.motor("mlx"))
        facetas.alternar(.origen(.huggingFace))
        let ids = ["d", "c", "b", "a"]
        let datos = Dictionary(filas.map { ($0.id, $0) }, uniquingKeysWith: { primero, _ in primero })
        #expect(FiltroInventario.filtrar(ids: ids, datos: datos, consulta: "", facetas: facetas) == ["d", "a"])
        #expect(FiltroInventario.filtrar(ids: ids, datos: datos, consulta: "alfa", facetas: facetas) == ["a"])
        #expect(FiltroInventario.filtrar(ids: ids, datos: datos, consulta: "llama", facetas: facetas).isEmpty)
        // La aguja es el nombre, el id y el motor, ya en minúsculas: «ALFA» y «a» encuentran lo mismo.
        #expect(FiltroInventario.filtrar(ids: ids, datos: datos, consulta: "a", facetas: facetas) == ["d", "a"])
    }

    @Test func losCostesDeDatosDeDiezMilFilasQuedanMedidos() {
        let total = 10_000
        let motores = ["mlx", "llama.cpp", "mtplx", "difusión"]
        func ms(_ desde: ContinuousClock.Instant) -> Double {
            let d = ContinuousClock.now - desde
            return Double(d.components.seconds) * 1_000
                + Double(d.components.attoseconds) / 1_000_000_000_000_000
        }
        // 1) Índice por id con bytes/origen/modalidades: el mismo trabajo que
        //    `reconstruirIndice`, con diccionarios y sin recorridos lineales.
        let inicioIndice = ContinuousClock.now
        var bytes: [String: Int64] = [:], origenes: [String: String] = [:]
        var modalidades: [String: [String?]] = [:]
        for i in 0..<total {
            let id = "modelo-\(i)"
            bytes[id] = Int64(i) * gib / 500
            if i % 3 == 0 { origenes[id] = "huggingface" }
            modalidades[id] = ["texto"]
        }
        var datos: [String: DatosFiltroFila] = [:]
        datos.reserveCapacity(total)
        for i in 0..<total {
            let id = "modelo-\(i)"
            datos[id] = DatosFiltroFila(id: id, nombre: "Modelo \(i)", claves: modalidades[id] ?? [],
                                        motor: motores[i % motores.count], estado: i % 7 == 0 ? .activo : .ocioso,
                                        bytesEnDisco: bytes[id], origen: origenes[id])
        }
        let indice = ms(inicioIndice)
        // 2) Recuento por valor de faceta sobre los datos ya construidos.
        let inicioRecuento = ContinuousClock.now
        var conteo: [ValorFaceta: Int] = [:]
        for fila in datos.values {
            for valor in fila.valoresFaceta { conteo[valor, default: 0] += 1 }
        }
        let recuento = ms(inicioRecuento)
        // 3) Orden por clave precalculada, como `reordenar` (sin recomponer la clave).
        let claves = (0..<total).map { "modelo \($0)" }
        let inicioOrden = ContinuousClock.now
        let orden = claves.sorted { $0.localizedCompare($1) == .orderedAscending }
        let ordenMs = ms(inicioOrden)
        #expect(conteo.count > 0 && orden.count == total)
        print("Datos de 10.000 filas: índice \(indice) ms · recuento \(recuento) ms · orden \(ordenMs) ms")
        #expect(indice < 100, "El índice de 10.000 filas tardó \(indice) ms")
        #expect(recuento < 100, "El recuento de 10.000 filas tardó \(recuento) ms")
        #expect(ordenMs < 100, "El orden de 10.000 filas tardó \(ordenMs) ms")
    }

    @Test func diezMilFilasBajanDeCincuentaMilisegundosPorPase() {
        let total = 10_000
        let motores = ["mlx", "llama.cpp", "mtplx", "difusión"]
        var ids: [String] = []
        var datos: [String: DatosFiltroFila] = [:]
        ids.reserveCapacity(total)
        datos.reserveCapacity(total)
        for indice in 0..<total {
            let id = "modelo-\(indice)"
            ids.append(id)
            datos[id] = DatosFiltroFila(
                id: id, nombre: "Modelo \(indice) de prueba",
                claves: ["texto"], motor: motores[indice % motores.count],
                estado: indice % 7 == 0 ? .activo : .ocioso,
                bytesEnDisco: Int64(indice) * gib / 500,
                origen: ["huggingface", "civitai", nil][indice % 3])
        }
        var facetas = FacetasInventario()
        facetas.alternar(.motor("mlx"))
        facetas.alternar(.origen(.huggingFace))
        let consulta = "modelo 9"

        var tiempos: [Double] = []
        var ultimaCuenta = 0
        for _ in 0..<3 {
            let inicio = ContinuousClock.now
            let salida = FiltroInventario.filtrar(ids: ids, datos: datos, consulta: consulta, facetas: facetas)
            let duracion = ContinuousClock.now - inicio
            tiempos.append(Double(duracion.components.seconds) * 1_000
                           + Double(duracion.components.attoseconds) / 1_000_000_000_000_000)
            ultimaCuenta = salida.count
        }
        #expect(ultimaCuenta > 0)
        let maximo = tiempos.max() ?? .infinity
        print("Pase de 10.000 filas: \(tiempos) ms (tope 50 ms)")
        #expect(maximo < 50, "Un pase de 10.000 filas tardó \(tiempos) ms; el tope es 50 ms")
    }
}

@Suite("Copy del lote y estado vacío", .estadoDePruebaPropio)
struct CopiaLoteTests {
    @Test func laBarraConcuerdaEnSingularYPlural() {
        #expect(BarraSeleccionInventario.texto(seleccionados: 1, ocultos: 0) == "1 seleccionado")
        #expect(BarraSeleccionInventario.texto(seleccionados: 2, ocultos: 0) == "2 seleccionados")
        #expect(BarraSeleccionInventario.texto(seleccionados: 2, ocultos: 1)
            == "2 seleccionados · 1 fuera del filtro")
    }

    @Test func elChipNombraLaFacetaCuandoElTituloSeRepite() {
        #expect(FiltrosFacetadosInventario.tituloChip(de: .tamano(.sinDato)) == "Tamaño: Sin dato")
        #expect(FiltrosFacetadosInventario.tituloChip(de: .origen(.sinDato)) == "Origen: Sin dato")
        #expect(FiltrosFacetadosInventario.tituloChip(de: .origen(.huggingFace)) == "Hugging Face")
        #expect(FiltrosFacetadosInventario.tituloChip(de: .estado(.ocioso)) == "Parado")
        #expect(FiltrosFacetadosInventario.tituloChip(de: .modalidad(ModalidadBrida.texto.rawValue)) == "Texto")
    }

    @Test func elVacioNombraLoQueDeVerdadFiltra() {
        let ambos = MensajeInventarioVacio.texto(hayTexto: true, hayFacetas: true)
        #expect(ambos.contains("búsqueda"))
        #expect(ambos.contains("filtros"))
        let soloTexto = MensajeInventarioVacio.texto(hayTexto: true, hayFacetas: false)
        #expect(soloTexto.contains("búsqueda"))
        #expect(!soloTexto.contains("Quita los filtros"))
        let soloFacetas = MensajeInventarioVacio.texto(hayTexto: false, hayFacetas: true)
        #expect(soloFacetas.contains("filtros"))
        #expect(!soloFacetas.contains("borra el texto"))
    }

    @Test func unTrabajoSinEfectoNoSeCuentaComoFallo() {
        let elemento = ElementoLote(id: "a", nombre: "A")
        let recuento = RecuentoLote([
            ResultadoElementoLote(elemento: elemento, estado: .sinEfecto, detalle: "Sin confirmar"),
        ])
        #expect(recuento.sinEfecto == 1)
        #expect(recuento.fallidos == 0)
        #expect(ProgresoLoteVista.etiqueta(.sinEfecto) == "Sin efecto")
        #expect(ProgresoLoteVista.etiqueta(.fallido) == "Error")
    }

    @Test func unFirmableSinHuellaSeBloqueaAntesDelClic() {
        #expect(PreparacionLote.bloqueoDeHuella(accionFirmable: "modelo.cargar", huella: nil) != nil)
        #expect(PreparacionLote.bloqueoDeHuella(accionFirmable: "modelo.cargar", huella: "") != nil)
        #expect(PreparacionLote.bloqueoDeHuella(accionFirmable: "modelo.cargar", huella: "abc") == nil)
        #expect(PreparacionLote.bloqueoDeHuella(accionFirmable: nil, huella: nil) == nil)
    }
}

@MainActor
@Suite("Proveedor de favoritos", .estadoDePruebaPropio)
struct ProveedorFavoritoTests {
    @Test func elOrigenRealDeB18SeNormalizaAlProveedorDeFavoritos() {
        #expect(MotorLoteInventarioReal.proveedor(origen: "huggingface") == .hf)
        #expect(MotorLoteInventarioReal.proveedor(origen: "hf") == .hf)
        #expect(MotorLoteInventarioReal.proveedor(origen: "civitai") == .civitai)
        #expect(MotorLoteInventarioReal.proveedor(origen: nil) == nil)
        #expect(MotorLoteInventarioReal.proveedor(origen: "otro") == nil)
    }
}

/// Ejecutor que no debe recibir ninguna orden: el cerrojo frena antes de llamar.
private struct EjecutorNunca: EjecutorBackend {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data("{}".utf8))
    }
}

@MainActor
@Suite("Cerrojo compartido del lote", .estadoDePruebaPropio)
struct CerrojoGestionTests {
    @Test func elCerrojoFrenaLaGestionIndividualYSeLibera() async {
        let gestion = AlmacenGestion(cliente: BackendCliente(ejecutor: EjecutorNunca()))
        #expect(!gestion.ocupado)
        gestion.bloquearPorLote("Lote en curso")
        #expect(gestion.ocupado)
        // La hoja de gestión individual no se abre ni se pide el impacto.
        await gestion.preparar(.eliminar, id: "qwen3-8b", nombre: "Qwen3 8B", modo: .papelera)
        #expect(gestion.solicitud == nil)
        gestion.desbloquearPorLote()
        #expect(!gestion.ocupado)
    }
}
