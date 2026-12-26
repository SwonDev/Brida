//
//  RediseñoBarraTests.swift — lo que se lee al abrir, la gráfica de memoria y los plegados
//
//  El icono y el panel salen de la misma instantánea, ninguna cifra se repite, todo
//  lo que no es memoria ni un aviso va plegado y el plegado se recuerda.
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import BarraBrida

// MARK: Lo que se lee al abrir

@Suite("El panel se lee de un vistazo", .estadoDePruebaPropio)
struct VistazoBarraTests {
    private func vistazo(_ instantanea: InstantaneaBarra, ahora: Date = Date()) -> VistazoBarra {
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)
        return VistazoBarra(instantanea: instantanea, indicador: indicador, global: EstadoGlobalBarra.resolver(
            estado: .viva(instantanea), instantanea: instantanea, obsoleta: false, indicador: indicador), ahora: ahora)
    }

    private func aviso(_ n: Int, severidad: String = "aviso") -> AvisoBarra {
        AvisoBarra(id: "a\(n)", texto: "Algo \(n)", severidad: severidad, fecha: nil, accion: nil)
    }

    @Test("La memoria se dice en grande frente al techo, con la misma lectura que el icono")
    func memoria() {
        let instantanea = instantaneaDe(consumos: [42.3], techo: 85)
        let vistazo = vistazo(instantanea)
        #expect(vistazo.cifra == "42,3 GB")
        #expect(vistazo.apoyo == "de 85 GB para modelos")
        #expect(IndicadorMemoriaBarra.resolver(instantanea: instantanea).textoIcono == "42,3 / 85 GB")
        #expect(vistazo.estado == nil, "si todo va bien no hay nada que explicar")
    }

    @Test("Debajo, la memoria de todo el Mac y cómo va, en una palabra")
    func memoriaDelMac() {
        let normal = vistazo(instantaneaDe(consumos: [42.3], techo: 104, presion: 1, usada: 56.2))
        #expect(normal.mac == "Mac: 56 de 128 GB")
        #expect(normal.reparto == RepartoMacBarra(modelos: 42.3 / 128, enUso: 56.2 / 128))
        #expect(normal.presion?.texto == "Normal" && normal.presion?.tono == .activo)
        let justa = vistazo(instantaneaDe(consumos: [], techo: 104, presion: 2, usada: 120))
        #expect(justa.mac == "Mac: 120 de 128 GB", "también sin ningún modelo cargado")
        #expect(justa.presion?.texto == "Elevada" && justa.presion?.tono == .trabajando)
        // Los pesos que un motor mapea del disco no salen en la cuenta de macOS: el Mac no puede usar menos que los modelos.
        #expect(vistazo(instantaneaDe(consumos: [42.3], techo: 104, usada: 30)).mac == "Mac: 42 de 128 GB")
        // Si falta medir un modelo, la cifra grande ya es la del Mac: no hay dos totales distintos.
        let aMedias = vistazo(instantaneaDe(consumos: [nil], presion: 1, wired: 60, usada: 71))
        #expect(aMedias.cifra == "≈60 GB" && aMedias.mac == nil && aMedias.presion?.texto == "Normal")
        #expect(vistazo(instantaneaDe(consumos: [42.3])).mac == nil, "sin lectura no hay cifra")
    }

    @Test("Un motor parado no es un servidor caído: se cuentan los que están en marcha")
    func motoresSinFalsaAlarma() {
        func servidor(_ clave: String, activo: Bool) -> ServidorBarra {
            ServidorBarra(id: clave, clave: clave, nombre: clave, motor: "splash", puerto: 8820, backendPuerto: nil, activo: activo,
                          modelo: clave, enVuelo: false, huellaGib: nil, propio: true)
        }
        var instantanea = instantaneaDe(consumos: [42.3])
        instantanea.servidores = [servidor("a", activo: false), servidor("b", activo: false)]
        #expect(vistazo(instantanea).plegadas["motores"] == "En reposo")
        instantanea.servidores.append(servidor("c", activo: true))
        #expect(vistazo(instantanea).plegadas["motores"] == "1 en marcha")
    }

    @Test("Sin nada cargado, sin lectura o a medias, lo dice con palabras y no con un cero")
    func sinCifra() {
        #expect(vistazo(instantaneaDe(consumos: [], wired: 60)).cifra == nil)
        #expect(vistazo(instantaneaDe(consumos: [], wired: 60)).apoyo == "Sin modelos cargados")
        #expect(vistazo(instantaneaDe(consumos: [nil], wired: 0)).cifra == nil)
        #expect(vistazo(instantaneaDe(consumos: [nil], wired: 60)).cifra == "≈60 GB")
    }

    @Test("Ninguna cifra sale dos veces: ni la del único modelo, ni la cuenta de avisos, ni el techo", arguments: [1, 2, 3])
    func sinRepetir(modelos: Int) {
        let ahora = Date(timeIntervalSince1970: 1_800_000_000)
        let motor = ResumenMotor(motorDePrueba("mlx-serve", version: "1.0", disponible: "1.1", situacion: "actualizacion"))
        let instantanea = instantaneaDe(consumos: [42.3, 11.2, 5.1].prefix(modelos).map { $0 }, techo: 85,
                                        avisos: (1...5).map { aviso($0) }, motores: [motor], usada: 71)
        let vistazo = vistazo(instantanea, ahora: ahora)
        var textos = [vistazo.cifra, vistazo.apoyo, vistazo.mac, vistazo.estado?.frase].compactMap(\.self)
            + vistazo.plegadas.filter { $0.key != "mas" }.values   // «Más», plegada, adelanta lo nuevo de dentro
        if vistazo.memoriaPorFila { textos += instantanea.modelosCargados.compactMap(\.ramGib).map(FormatoNumeros.gib) }
        textos.append(RetencionBarra.textoPie(retencion: instantanea.retencion, cargados: instantanea.modelosCargados,
                                              todos: instantanea.modelos))
        let cifras = textos.flatMap { $0.matches(of: /[0-9]+(?:[.,][0-9]+)? ?(?:GB|MB|%|min|h|s|avisos?|modelos?)\b/).map { String($0.output) } }
        #expect(Set(cifras).count == cifras.count, "\(cifras)")
        #expect(vistazo.memoriaPorFila == (modelos > 1))
        #expect(vistazo.estado == nil, "los avisos se leen uno a uno: contarlos arriba los repite")
    }

    @Test("Si lo único que ocupa memoria es Ollama o un proceso suelto, su fila no repite la cifra grande", arguments: [false, true])
    @MainActor
    func sinRepetirLoDeFuera(suelto: Bool) throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        func consumidores(_ instantanea: InstantaneaBarra) -> (VistazoBarra, ConsumidoresBarra) {
            let vistazo = vistazo(instantanea)
            let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas), ejecutor: EjecutorBarra(binario: prueba.rutas.control, entorno: [:]),
                             sistema: SistemaBarraFalso(), preferencias: PreferenciasEnMemoriaBarra(), wiredDirecto: { nil })
            return (vistazo, ConsumidoresBarra(vm: vm, instantanea: instantanea, conMemoria: vistazo.memoriaPorFila))
        }
        let proceso = SueltoBarra(pid: 88, ramGib: 42.3, orden: "llama-server", puertos: [8820])
        let ollama = ExternoBarra(aplicacion: .ollama, pids: [10], ramGib: 42.3)
        var instantanea = instantaneaDe(techo: 85, sueltos: suelto ? [proceso] : [])
        instantanea.externos = suelto ? [] : [ollama]
        let (solo, filas) = consumidores(instantanea)
        #expect(solo.cifra == "42,3 GB")
        #expect(filas.memoria(proceso) == nil)
        #expect(filas.memoria(ollama) == nil)
        // Un servicio también ocupa: solo, no repite la cifra; con otro, cada uno dice la suya.
        var servicio = instantaneaDe(techo: 85)
        servicio.servicios = [ServicioBarra(id: "buscador", nombre: "Buscador", ramGib: 1.4)]
        #expect(vistazo(servicio).cifra == "1,4 GB" && !vistazo(servicio).memoriaPorFila)
        servicio.externos = [ollama]
        #expect(vistazo(servicio).cifra == "43,7 GB" && vistazo(servicio).memoriaPorFila)
        // Con los dos, cada fila dice qué parte es suya.
        var ambos = instantaneaDe(techo: 85, sueltos: [proceso])
        ambos.externos = [ollama]
        let (total, conDatos) = consumidores(ambos)
        #expect(total.cifra == "84,6 GB")
        #expect(conDatos.memoria(proceso) == "42,3 GB" && conDatos.memoria(ollama) == "42,3 GB")
    }

    @Test("Todo lo que no es memoria ni un aviso va plegado, y cada sección se resume en una línea")
    func plegado() {
        let resumen = vistazo(instantaneaDe(consumos: [42.3], techo: 85)).plegadas
        #expect(Set(resumen.keys) == Set(BarraVM.secciones).subtracting(["memoria"]), "la del Mac se resume en su propia línea")
        #expect(resumen.values.allSatisfy { !$0.contains("\n") })
        #expect(resumen["mas"] == "" && resumen.filter { $0.value.isEmpty }.count == 1, "«Más» solo avisa de lo nuevo")
        #expect(resumen["novedades"] == "Todo al día")
        #expect(resumen["almacenamiento"] == "Sin datos")
    }
}

@Suite("La gráfica de la última hora", .estadoDePruebaPropio)
struct HistorialMemoriaBarraTests {
    private let inicio = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Un punto por minuto; dentro del minuto se queda con el pico, y lo de hace más de una hora se va")
    func anota() {
        var historial = HistorialMemoriaBarra()
        let primerMinuto = [(10, 0), (30, 15), (12, 30)].map { historial.anotar($0.0, ahora: inicio.addingTimeInterval($0.1)) }
        #expect(primerMinuto == [true, false, false])
        #expect(historial.muestras.map(\.gib) == [30])
        let despues = [(12, 60), (.nan, 120), (8, 3_640)].map { historial.anotar($0.0, ahora: inicio.addingTimeInterval($0.1)) }
        #expect(despues == [true, false, true])
        #expect(historial.muestras.map(\.gib) == [12, 8])
    }

    @Test("Un rato sin barra es un hueco, no una línea recta")
    func huecos() {
        let minutos = [0, 1, 2, 20, 21]
        let historial = HistorialMemoriaBarra(minutos.map { MuestraMemoriaBarra(fecha: inicio.addingTimeInterval(Double($0) * 60), gib: 5) })
        #expect(historial.tramos.map(\.count) == [3, 2])
        let ahora = inicio.addingTimeInterval(22 * 60)
        #expect(historial.muestra(en: 1, ahora: ahora)?.fecha == inicio.addingTimeInterval(21 * 60))
        #expect(historial.muestra(en: 1 - 10.0 / 60, ahora: ahora) == nil, "ahí no hay dato que enseñar")
    }

    @Test("Un reloj que retrocede no deja puntos del futuro")
    func reloj() {
        var historial = HistorialMemoriaBarra([MuestraMemoriaBarra(fecha: inicio.addingTimeInterval(9_000), gib: 1)])
        historial.anotar(2, ahora: inicio)
        #expect(historial.muestras == [MuestraMemoriaBarra(fecha: inicio, gib: 2)])
    }

    @Test("Sobrevive a cerrar la barra, y un archivo dañado empieza de cero")
    func guarda() throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "historial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = HistorialMemoriaArchivo(url: carpeta.appending(path: "memoria.json"))
        #expect(archivo.leer().muestras.isEmpty)
        archivo.guardar(HistorialMemoriaBarra([MuestraMemoriaBarra(fecha: inicio, gib: 7.5)]))
        #expect(archivo.leer().muestras == [MuestraMemoriaBarra(fecha: inicio, gib: 7.5)])
        try Data("roto".utf8).write(to: archivo.url)
        #expect(archivo.leer().muestras.isEmpty)
    }

    @Test("El techo y el pico caben siempre en la gráfica, y ahora está a la derecha")
    func escala() {
        let ahora = inicio.addingTimeInterval(3_600)
        let tramos = GraficaMemoriaBarra.tramos(HistorialMemoriaBarra([MuestraMemoriaBarra(fecha: inicio, gib: 90)]), actual: 40, ahora: ahora)
        let escala = GraficaMemoriaBarra.escala(tramos, techo: 85)
        #expect(escala > 90)
        let tamano = CGSize(width: 100, height: 40)
        let puntos = tramos.joined().map { GraficaMemoriaBarra.punto($0, ahora: ahora, escala: escala, en: tamano) }
        #expect(puntos.map(\.x) == [0, 100])
        #expect(puntos.allSatisfy { (0...40).contains($0.y) } && puntos[0].y < puntos[1].y)
    }
}

// MARK: Estado global

@Suite("Estado global en una frase y su tono", .estadoDePruebaPropio)
struct EstadoGlobalTests {
    @Test("Error de lectura: tono error y el motivo")
    func error() {
        let global = EstadoGlobalBarra.resolver(estado: .error("No puedo leer"), instantanea: nil,
                                                obsoleta: false, indicador: nil)
        #expect(global.tono == .error)
        #expect(global.frase == "No puedo leer")
    }

    @Test("Leyendo: tono desconocido")
    func cargando() {
        let global = EstadoGlobalBarra.resolver(estado: .cargando, instantanea: nil,
                                                obsoleta: false, indicador: nil)
        #expect(global.tono == .desconocido)
        #expect(global.frase == "Leyendo el estado…")
    }

    @Test("Obsoleta: tono trabajando y avisa que es la última lectura")
    func obsoleta() {
        let instantanea = instantaneaDe(consumos: [42.3], techo: 85)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea, estadoObsoleto: true)
        let global = EstadoGlobalBarra.resolver(estado: .obsoleta(instantanea, motivo: "fallo"),
                                                instantanea: instantanea, obsoleta: true, indicador: indicador)
        #expect(global.tono == .trabajando)
        #expect(global.frase == "El estado no está al día. Ves lo último que se sabía")
    }

    @Test("Sin modelos cargados: tono desconocido")
    func sinModelos() {
        let instantanea = instantaneaDe()
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)
        let global = EstadoGlobalBarra.resolver(estado: .viva(instantanea), instantanea: instantanea,
                                                obsoleta: false, indicador: indicador)
        #expect(global.tono == .desconocido)
        #expect(global.frase == "Sin modelos cargados")
    }

    @Test("Estable con tareas en curso: cuenta las tareas")
    func estableConTareas() {
        let instantanea = instantaneaDe(consumos: [42.3], techo: 85, descargas: [descargaEnCurso()])
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)
        let global = EstadoGlobalBarra.resolver(estado: .viva(instantanea), instantanea: instantanea,
                                                obsoleta: false, indicador: indicador)
        #expect(global.tono == .activo)
        #expect(global.frase == "Todo estable · 1 tarea en curso o en cola")
    }

    @Test("Estable sin tareas")
    func estable() {
        let instantanea = instantaneaDe(consumos: [42.3], techo: 85)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)
        let global = EstadoGlobalBarra.resolver(estado: .viva(instantanea), instantanea: instantanea,
                                                obsoleta: false, indicador: indicador)
        #expect(global.tono == .activo)
        #expect(global.frase == "Todo estable")
    }
}

// MARK: Progreso de generaciones en curso

@Suite("Generaciones en curso con progreso", .estadoDePruebaPropio)
struct GeneracionesEnCursoTests {
    @Test("Progreso «12/30 pasos» y fracción")
    func progreso() {
        let generacion = GeneracionEnCursoBarra(id: "g1", actualizado: Date(timeIntervalSince1970: 0),
                                                hechos: 12, total: 30, unidad: "pasos")
        #expect(generacion.progresoTexto == "12/30 pasos")
        let ingles = RegistroIdiomaActivo()
        ingles.poner(.ingles)
        RegistroIdiomaActivo.$compartido.withValue(ingles) {
            #expect(generacion.progresoTexto == "12/30 steps")
        }
        #expect(abs((generacion.fraccion ?? 0) - 0.4) < 0.0001)
    }

    @Test("Sin unidad usa «pasos»; sin progreso devuelve nil")
    func sinUnidadYSinProgreso() {
        let conUnidadVacia = GeneracionEnCursoBarra(id: "g1", actualizado: Date(timeIntervalSince1970: 0),
                                                    hechos: 3, total: 9, unidad: "")
        #expect(conUnidadVacia.progresoTexto == "3/9 pasos")
        let sinProgreso = GeneracionEnCursoBarra(id: "g2", actualizado: Date(timeIntervalSince1970: 0),
                                                 hechos: nil, total: nil, unidad: nil)
        #expect(sinProgreso.progresoTexto == nil)
        #expect(sinProgreso.fraccion == nil)
    }

    @Test("desde recoge preparado y en_curso de tipo generar, con el progreso de meta")
    func desdeRecogeEnCurso() throws {
        let trabajos: [[String: Any]] = [
            ["tipo": "generar", "estado": "en_curso", "id": "g1", "actualizado": 100.0,
             "meta": ["progreso": ["hechos": 5, "total": 20, "unidad": "imágenes"]]],
            ["tipo": "generar", "estado": "completado", "id": "g2", "actualizado": 90.0],
            ["tipo": "otro", "estado": "en_curso", "id": "g3", "actualizado": 80.0],
        ]
        let generaciones = GeneracionesBarra.desde(trabajos)
        #expect(generaciones.enCurso.count == 1)
        #expect(generaciones.enCurso.first?.id == "g1")
        #expect(generaciones.enCurso.first?.progresoTexto == "5/20 imágenes")
        #expect(generaciones.total == 1)
    }
}

// MARK: Plegados recordados

@MainActor
@Suite("El plegado se recuerda entre aperturas", .estadoDePruebaPropio)
struct PlegadosBarraTests {
    private func nuevaVM(con preferencias: PreferenciasEnMemoriaBarra, prueba: RutasDePrueba) -> BarraVM {
        BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()),
                ejecutor: EjecutorBarra(binario: prueba.rutas.control, entorno: [:]),
                sistema: SistemaBarraFalso(),
                preferencias: preferencias,
                wiredDirecto: { nil })
    }

    @Test("Una decisión explícita se guarda y un VM nuevo la recuerda")
    func decisionExplicitaSeRecuerda() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let preferencias = PreferenciasEnMemoriaBarra()
        let vm = nuevaVM(con: preferencias, prueba: prueba)
        #expect(BarraVM.secciones.allSatisfy { !vm.estaAbierta($0) }, "al abrir por primera vez, todo plegado")
        vm.alternarSeccion("memoria")
        #expect(vm.estaAbierta("memoria"))
        #expect(preferencias.leerSecciones() == ["memoria": true])

        let vm2 = nuevaVM(con: preferencias, prueba: prueba)
        #expect(vm2.estaAbierta("memoria"))
    }

    @Test("Con la tecla Opción se abren y se cierran todas a la vez")
    func desplegarYPlegarTodo() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let preferencias = PreferenciasEnMemoriaBarra()
        let vm = nuevaVM(con: preferencias, prueba: prueba)
        vm.alternarSeccion("motores", todas: true)
        #expect(BarraVM.secciones.allSatisfy { vm.estaAbierta($0) })
        #expect(preferencias.leerSecciones()["actividadReciente"] == true)
        vm.alternarSeccion("memoria", todas: true)
        #expect(BarraVM.secciones.allSatisfy { !vm.estaAbierta($0) })
    }

    @Test("establecerSeccion fija el estado sin alternar (uso de capturas)")
    func establecerSinAlternar() throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let preferencias = PreferenciasEnMemoriaBarra()
        let vm = nuevaVM(con: preferencias, prueba: prueba)
        vm.establecerSeccion("salud", abierta: false)
        #expect(vm.estaAbierta("salud") == false)
        vm.establecerSeccion("salud", abierta: false)  // fijar otra vez no alterna
        #expect(vm.estaAbierta("salud") == false)
        vm.establecerSeccion("salud", abierta: true)
        #expect(vm.estaAbierta("salud") == true)
    }

    @Test("La memoria se anota en cada pasada, también cuando no hay nada cargado")
    func anotaLaMemoria() async throws {
        let prueba = try RutasDePrueba()
        defer { prueba.limpiar() }
        let archivo = HistorialMemoriaArchivo(url: prueba.home.appending(path: "memoria-barra.json"))
        let vm = BarraVM(lector: LectorBarra(rutas: prueba.rutas, procesos: ProcesosFake(), red: RedFake()),
                         ejecutor: EjecutorBarra(binario: prueba.rutas.control, entorno: [:]), sistema: SistemaBarraFalso(),
                         preferencias: PreferenciasEnMemoriaBarra(), historial: archivo, wiredDirecto: { nil })
        await vm.refrescar()
        #expect(vm.historialMemoria.muestras.map(\.gib) == [0])
        #expect(archivo.leer() == vm.historialMemoria)
    }
}

// MARK: Memoria veraz, coherencia de actividad y acción de avisos (coherencia de la barra)

@Suite("Memoria veraz: una sola fuente para cifra y pista", .estadoDePruebaPropio)
struct MemoriaVerazTests {
    @Test("Sin modelos cargados la sección dice el estado: no mide ni ofrece «Reintentar»")
    func sinModelosDiceElEstado() {
        let instantanea = instantaneaDe(consumos: [], wired: 60)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)
        #expect(indicador.origen == .sinModelos)
        #expect(indicador.textoSinCifra == "Sin modelos cargados")
    }

    @Test("El swap muestra su cifra y su fracción; sin lectura no hay fila")
    func swap() {
        let instantanea = instantaneaDe(consumos: [42.3])
        #expect(DetalleMemoriaBarra.textoSwap(instantanea) == nil)
        var conSwap = instantanea
        conSwap.swapUsadaGib = 1.8
        conSwap.swapTotalGib = 8
        #expect(DetalleMemoriaBarra.textoSwap(conSwap) == "1,8 / 8 GB")
        #expect(abs((DetalleMemoriaBarra.fraccionSwap(conSwap) ?? 0) - 1.8 / 8) < 0.0001)
    }

    @Test("Los consumidores se ordenan de mayor a menor y el mayor se destaca")
    func ordenConsumos() {
        let instantanea = instantaneaDe(consumos: [5, 20, 10])
        let orden = ModelosBarraVista.ordenConsumos(instantanea.modelosCargados)
        #expect(orden.map(\.ramGib) == [20, 10, 5])
        #expect(orden.first?.id == "m1")
    }

    @Test("Un modelo activo sin huella sigue en la lista con sus acciones")
    func huellaIncompletaConservaListaYAcciones() {
        let instantanea = instantaneaDe(consumos: [nil], wired: 60)
        // La lista y las acciones se conservan: el modelo sigue cargado y ordenable.
        #expect(ModelosBarraVista.ordenConsumos(instantanea.modelosCargados).map(\.id) == ["m0"])
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)
        #expect(indicador.origen == .sistema)
        #expect(indicador.resumenPanel == "en todo el Mac, aproximado")
    }
}

@MainActor
@Suite("Cabecera, franja y actividad cuentan lo mismo", .estadoDePruebaPropio)
struct CoherenciaActividadTests {
    private static func descargaPendiente() -> DescargaBarra {
        DescargaBarra(id: "p1", que: "Modelo Y", mensaje: nil, estado: "pendiente", bytesTotal: nil,
                      bytesHechos: nil, destino: nil, archivo: nil, carpeta: nil, origen: nil,
                      creado: nil, actualizado: nil, pausable: false, motivoNoPausable: nil)
    }

    @Test("Una descarga pendiente cuenta en cabecera, franja, resumen y apertura")
    func pendienteCuentaIgual() {
        let instantanea = instantaneaDe(descargas: [Self.descargaPendiente()])
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)
        let global = EstadoGlobalBarra.resolver(estado: .viva(instantanea), instantanea: instantanea,
                                                obsoleta: false, indicador: indicador)
        #expect(global.tono == .trabajando)
        #expect(global.frase == "Sin modelos cargados · 1 tarea en curso o en cola")
        #expect(instantanea.tareasEnCurso == 1, "así que su bloque se enseña")
    }
}

@Suite("Todo aviso tiene acción", .estadoDePruebaPropio)
struct AccionAvisosTests {
    @Test("El aviso del backend conserva su acción; sin ella, lleva a donde se resuelve")
    func todaAvisoTieneAccion() {
        let conCaso = AvisoBarra(id: "a", texto: "x", severidad: "aviso", fecha: nil,
                                 accion: "reintentar:h3video")
        let conChat = AvisoBarra(id: "b", texto: "y", severidad: "aviso", fecha: nil,
                                 accion: "recargar:inkling-2-mini")
        let sinAccion = AvisoBarra(id: "c", texto: "z", severidad: "aviso", fecha: nil, accion: nil)
        #expect(AvisosBarraVista.accion(conCaso) == "Reintentar")
        #expect(AvisosBarraVista.accion(conChat) == "Recargar")
        #expect(AvisosBarraVista.accion(sinAccion) == DestinoAviso.avisos.titulo)
        #expect(sinAccion.destino.enlace?.absoluteString == "brida://avisos")
    }

    @Test("La barra puede abrir todos los destinos de un aviso, y solo esos", arguments: [
        ("acceso:por-renovar", "arreglar:acceso_por_renovar:acceso", "brida://arreglar/acceso_por_renovar:acceso"),
        ("caida:qwen4-35b-a3b", nil, "brida://modelo/qwen4-35b-a3b"),
        ("motor-cve:mlx-vlm:0.9", nil, "brida://seccion/motores?motor=mlx-vlm"),
        ("splash:mitigacion:1.9", nil, "brida://seccion/motores?motor=splash"),
        ("volumen:Datos", nil, "brida://seccion/almacenamiento"), ("almacenamiento", nil, "brida://seccion/almacenamiento"),
        ("acceso:permiso", "permiso-discos",
         "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
        ("acceso:permiso", nil, "brida://avisos"), ("cache:1234", nil, "brida://avisos"),
        ("caida:../../x", nil, "brida://avisos"), ("algo:nuevo", "arreglar:../x", "brida://avisos"),
    ] as [(String, String?, String)])
    func destinos(clave: String, accion: String?, enlace: String) throws {
        let url = try #require(DestinoAviso(clave: clave, accion: accion).enlace)
        #expect(url.absoluteString == enlace)
        #expect(EnlaceGeneracionBrida.esAbrirDesdeBarra(url))
    }

    @Test("Un enlace que no es de un aviso se rechaza", arguments: [
        "brida://arreglar/x", "brida://arreglar/a:b?c=1", "brida://modelo/../x", "brida://modelo/M", "brida://avisos/x",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
    ])
    func enlacesAjenos(texto: String) throws {
        #expect(!EnlaceGeneracionBrida.esAbrirDesdeBarra(try #require(URL(string: texto))))
    }

    @Test("Las rutas rotas se reparan desde la barra, sin abrir Brida")
    func reparaEnElSitio() {
        #expect(DestinoAviso(clave: "rutas:muertas", accion: "reparar-rutas") == .repararRutas)
        #expect(DestinoAviso.repararRutas.enlace == nil)
        let hecho = AccionBarra.repararRutas.mensaje(de: ResultadoBarra(codigo: 0, salida: #"{"error":null,"mensaje":"Listo"}"#, error: ""))
        #expect(hecho?.texto == "Listo" && hecho?.correcto == true)
        let fallo = AccionBarra.repararRutas.mensaje(
            de: ResultadoBarra(codigo: 0, salida: #"{"error":{"codigo":"x","mensaje":"No se pudo"}}"#, error: ""))
        #expect(fallo?.texto == "No se pudo" && fallo?.correcto == false)
    }
}

@Suite("El puerto de un modelo se cambia desde la barra", .estadoDePruebaPropio)
struct PuertoBarraTests {
    @Test("Fijar, soltar y pasar a otro son la misma orden; un puerto del sistema no se pide")
    func ordenes() {
        #expect(AccionBarra.puerto(id: "m", puerto: 8815).argumentos == ["puerto", "m", "8815", "--json"])
        #expect(AccionBarra.puerto(id: "m", puerto: nil).argumentos == ["puerto", "m", "auto", "--json"])
        #expect(AccionBarra.puerto(id: "m", puerto: 80).argumentos == nil)
        #expect(AccionBarra.puerto(id: "../m", puerto: nil).argumentos == nil)
    }

    @Test("Propone el siguiente que ningún servidor de Brida tiene")
    func siguiente() {
        func servidor(_ clave: String, _ puerto: Int, _ interno: Int?) -> ServidorBarra {
            ServidorBarra(id: clave, clave: clave, nombre: clave, motor: nil, puerto: puerto, backendPuerto: interno,
                          activo: false, modelo: nil, enVuelo: false, huellaGib: nil, propio: true)
        }
        let servidores = [servidor("a", 8810, nil), servidor("b", 8811, 8812)]
        #expect(MenuPuertoBarra.siguienteLibre(tras: 8810, servidores: servidores) == 8813)
        #expect(MenuPuertoBarra.siguienteLibre(tras: 65535, servidores: []) == nil)
    }

    @Test("Lo que responde el backend se dice en una frase")
    func respuestas() {
        func mensaje(_ json: String) -> (texto: String, correcto: Bool)? {
            AccionBarra.puerto(id: "m", puerto: 8815).mensaje(de: ResultadoBarra(codigo: 0, salida: json, error: ""))
        }
        let fijado = mensaje(#"{"error":null,"puerto":8815,"puerto_fijo":true}"#)
        #expect(fijado?.correcto == true && fijado?.texto.contains("8815") == true)
        let ocupado = mensaje(#"{"error":{"codigo":"puerto-ocupado","mensaje":"x"},"puerto":null,"ocupado_por":{"nombre":"Otra app"}}"#)
        #expect(ocupado?.correcto == false && ocupado?.texto.contains("Otra app") == true)
        let sinAplicar = mensaje(#"{"error":{"codigo":"sincronizar","mensaje":"x"},"puerto":8815,"puerto_fijo":true}"#)
        #expect(sinAplicar?.correcto == false && sinAplicar?.texto.contains("se guardó") == true)
        #expect(mensaje("nada")?.correcto == false)
    }
}

@Suite("Las capturas de estado se ejercitan y conservan su contexto", .estadoDePruebaPropio)
struct CapturaCargaMaximaTests {
    @Test("Con un modelo activo y techo, la carga máxima se acerca al 93 % del techo")
    func maximoSeAcercaAlTecho() throws {
        let instantanea = instantaneaDe(consumos: [20], techo: 85)
        let maxima = instantanea.paraCapturaCargaMaxima()
        let modelo = try #require(maxima.modelosCargados.first)
        #expect((modelo.ramGib ?? 0) > 78)
        #expect(maxima.presionMemoria == 2)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: maxima)
        #expect((indicador.fraccionTecho ?? 0) >= 0.9)
    }

    @Test("Sin modelo activo la captura devuelve la instantánea tal cual")
    func sinModeloDevuelveLaInstantanea() {
        let instantanea = instantaneaDe(consumos: [], techo: 85)
        #expect(instantanea.paraCapturaCargaMaxima() == instantanea)
    }

    @Test("reemplazarAvisos conserva techo, presión, servidores, generaciones y perfil")
    func reemplazarAvisosConservaElContexto() {
        var instantanea = instantaneaDe(consumos: [20], techo: 104, presion: 2)
        instantanea.servidores = [servidorDePrueba()]
        instantanea.generaciones = GeneracionesBarra(total: 0, recientes: [], enCurso: [generacionDePrueba()])
        instantanea.perfilRendimiento = "Equilibrado"
        let conAvisos = instantanea.reemplazarAvisos([avisoDePrueba()])
        #expect(conAvisos.avisos.count == 1)
        #expect(conAvisos.paraModelosGib == 104)
        #expect(conAvisos.presionMemoria == 2)
        #expect(conAvisos.servidores.count == 1)
        #expect(conAvisos.generaciones.enCurso.count == 1)
        #expect(conAvisos.perfilRendimiento == "Equilibrado")
    }

    @Test("El pipeline de capturas: fixture antes de la simulación, máximo conserva todo")
    func maximoSobreviveAlFixture() throws {
        var instantanea = instantaneaDe(consumos: [20], techo: 104)
        instantanea.servidores = [servidorDePrueba()]
        instantanea.generaciones = GeneracionesBarra(total: 0, recientes: [], enCurso: [generacionDePrueba()])
        // El orden del pipeline: primero el fixture de avisos, después la simulación.
        let conFixture = instantanea.reemplazarAvisos([avisoDePrueba()])
        let maxima = conFixture.paraCapturaCargaMaxima()
        #expect(maxima.paraModelosGib == 104)
        #expect(maxima.presionMemoria == 2)
        #expect(maxima.avisos.count == 1)
        #expect(maxima.servidores.count == 1)
        #expect(maxima.generaciones.enCurso.count == 1)
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: maxima)
        #expect(indicador.textoIcono == "96,7 / 104 GB")
        #expect((indicador.fraccionTecho ?? 0) >= 0.9)
    }

    @Test("El fixture antes de la simulación deja la captura vacía de verdad")
    func fixtureAntesDeVacioDejaVacio() {
        let instantanea = instantaneaDe(consumos: [20], techo: 104, descargas: [descargaEnCurso()])
        let conFixture = instantanea.reemplazarAvisos([avisoDePrueba(), avisoDePrueba()])
        let vacia = conFixture.paraCapturaVacia()
        #expect(vacia.avisos.isEmpty)
        #expect(vacia.historialAvisos.isEmpty)
        #expect(vacia.detectados.isEmpty)
        #expect(vacia.modelosCargados.isEmpty)
        #expect(vacia.descargas.isEmpty)
    }
}

/// Un servidor de harness para las pruebas de captura (no propio).
private func servidorDePrueba() -> ServidorBarra {
    ServidorBarra(id: "instancia:omp", clave: "omp", nombre: "OMP", motor: nil, puerto: 8812,
                  backendPuerto: 8813, activo: true, modelo: nil, enVuelo: false, huellaGib: nil,
                  propio: false)
}

/// Una generación en curso con progreso, para las pruebas de captura.
private func generacionDePrueba() -> GeneracionEnCursoBarra {
    GeneracionEnCursoBarra(id: "gen-1", actualizado: Date(timeIntervalSince1970: 0),
                           hechos: 12, total: 30, unidad: "pasos")
}

/// Un aviso de prueba para los pipelines de captura.
private func avisoDePrueba() -> AvisoBarra {
    AvisoBarra(id: "fixture-1", texto: "algo del fixture", severidad: "aviso",
               fecha: Date(timeIntervalSince1970: 0), accion: nil)
}

// MARK: Ayudantes

/// Una descarga «descargando» con progreso, para las pruebas de actividad.
private func descargaEnCurso() -> DescargaBarra {
    DescargaBarra(id: "d1", que: "Modelo X", mensaje: nil, estado: "descargando",
                  bytesTotal: 10_000_000_000, bytesHechos: 5_000_000_000,
                  destino: nil, archivo: nil, carpeta: nil, origen: nil,
                  creado: Date(timeIntervalSince1970: 0), actualizado: Date(timeIntervalSince1970: 0),
                  pausable: true, motivoNoPausable: nil)
}

/// Instantánea de prueba con los campos que interesan a cada suite.
private func instantaneaDe(
    consumos: [Double?] = [],
    techo: Double? = nil,
    sueltos: [SueltoBarra] = [],
    presion: Int? = nil,
    descargas: [DescargaBarra] = [],
    avisos: [AvisoBarra] = [],
    detectados: [DetectadoBarra] = [],
    motores: [ResumenMotor] = [],
    generaciones: GeneracionesBarra = .vacias,
    almacenamientos: InventarioAlmacenamientos? = nil,
    autopiloto: ResumenAutopilotoBarra = .vacio,
    actualizandoMotores: Bool = false,
    discoConectado: Bool? = nil,
    wired: Double = 60,
    ramTotal: Double = 128,
    usada: Double? = nil
) -> InstantaneaBarra {
    let modelos = consumos.enumerated().map { indice, ram in
        ModeloBarra(id: "m\(indice)", nombre: "Modelo \(indice)", identificadorCompleto: "m\(indice)",
                    motor: "mlx", motorElegido: nil, servidorPropio: false, activo: true, trabajando: false,
                    ramGib: ram, usuarios: [], contexto: nil, contextoMax: nil, vision: false,
                    opcionesContexto: [], razonamiento: "auto", razonamientoForzar: false,
                    nivelesRazonamiento: [], motores: [], tokS: nil)
    }
    var instancia = InstantaneaBarra(
        capturado: Date(timeIntervalSince1970: 0), modelos: modelos, sueltos: sueltos,
        wiredGib: wired, ramTotalGib: ramTotal, descargas: descargas, avisos: avisos,
        historialAvisos: [], detectados: detectados, modelosImagen: [],
        cuentas: [], discoLibreGib: nil,
        discoTotalGib: nil, actualizandoMotores: actualizandoMotores, vigilanteUltima: nil
    )
    instancia.memoriaUsadaGib = usada
    instancia.motores = .lista(motores)
    instancia.generaciones = generaciones
    instancia.autopiloto = autopiloto
    instancia.almacenamientos = almacenamientos
    instancia.paraModelosGib = techo
    instancia.presionMemoria = presion
    instancia.discoConectado = discoConectado
    return instancia
}