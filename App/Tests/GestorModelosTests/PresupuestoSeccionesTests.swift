//
//  PresupuestoSeccionesTests.swift — lo que puede costar abrir cada sección
//
//  Cuenta trabajo y no milisegundos, así que da lo mismo en un Mac parado que en uno cargado: cuántas veces se monta la
//  sección, cuántas consultas hace al servicio, cuántas veces se evalúa la ventana y si enseña un indicador de carga
//  donde ya había datos. Se monta la ventana de verdad, con sus secciones de verdad: una lectura nueva cuenta aunque
//  nadie toque esta prueba. Una sección sin fila en la tabla también falla.
//
//  Si falla porque una sección necesita de verdad otra consulta, se sube su número aquí, en el mismo cambio y con el
//  motivo. Si no hay motivo, lo que sobra es la consulta.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Presupuesto de cada sección", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct PresupuestoSeccionesTests {
    /// Consultas al servicio de la primera visita, con la app recién abierta. Al volver enseguida, ninguna.
    private static let consultas: [String: Int] = [
        "inicio": 10, "inventario": 9, "recomendados": 7, "estudio": 10, "galeria": 1, "descargas": 3, "hf": 9,
        "civitai": 2, "asistente": 7, "motores": 10, "harnesses": 8, "perfiles": 1, "actividad": 9, "uso": 4,
        "almacenamiento": 10, "cuentas": 1, "ajustes": 9, "semantica": 1, "favoritos": 0, "x": 0, "proyectos": 8,
    ]
    /// Las que sí preguntan al volver enseguida, porque lo de hace un momento ya no sirve: la salud del sistema (Inicio),
    /// la memoria libre (Estudio), las peticiones que se están atendiendo (Actividad) y lo que se acaba de
    /// crear, que es a lo que se viene desde el Estudio (Galería).
    private static let alVolver = ["inicio": 1, "estudio": 1, "actividad": 1, "galeria": 1]
    /// Las curvas de Motores y el inventario salen de las mismas dos medidas, pero no a la vez: el catálogo va primero.
    private static let dosVeces = ["motores": ["benchmark-multimedia_--json", "medidas_--json"]]
    /// Evaluaciones del cuerpo de la ventana por cada cambio de sección.
    private static let evaluacionesDeVentana = 4

    /// Contesta como el servicio y apunta cada consulta.
    private nonisolated final class Contador: EjecutorBackend, @unchecked Sendable {
        private let respuestas: RespuestasDeMuestra
        private let cerrojo = NSLock()
        private var ordenes: [String] = []
        private var enCurso = 0
        private var ultima = ContinuousClock.now
        private var cerrado = false
        private var esperas: [CheckedContinuation<Void, Never>] = []

        init(_ respuestas: RespuestasDeMuestra) { self.respuestas = respuestas }

        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            // Con entrada, dos preguntas del mismo nombre solo son la misma si llevan lo mismo dentro.
            let entrada = jsonStdin.map { " \(String(decoding: $0, as: UTF8.self).prefix(90))" } ?? ""
            cerrojo.withLock {
                ordenes.append(RespuestasDeMuestra.nombre(orden, jsonStdin) + entrada)
                enCurso += 1
            }
            defer { cerrojo.withLock { (enCurso, ultima) = (enCurso - 1, .now) } }
            await withCheckedContinuation { continuacion in
                let sigue = cerrojo.withLock {
                    if cerrado { esperas.append(continuacion) }
                    return !cerrado
                }
                if sigue { continuacion.resume() }
            }
            let respuesta = try await respuestas.ejecutar(orden, jsonStdin: jsonStdin)
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Self.deAhora(respuesta.datos))
        }

        /// Las muestras llevan la hora en que se grabaron, y lo de hace meses se vuelve a pedir siempre.
        private static func deAhora(_ datos: Data) -> Data {
            guard var objeto = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
                  objeto["capturado"] is String else { return datos }
            objeto["capturado"] = ISO8601DateFormatter().string(from: Date())
            // Una página corta con otra detrás la pide sola: aquí se cuenta lo que cuesta abrir, no seguir bajando.
            if objeto["siguiente_cursor"] != nil { objeto["siguiente_cursor"] = NSNull() }
            return (try? JSONSerialization.data(withJSONObject: objeto)) ?? datos
        }

        /// Un proceso tarda en contestar, y mientras tanto la sección hace todas sus preguntas. Aquí eso no se mide con
        /// un reloj: no contesta nadie hasta que se abre.
        func contestar(_ si: Bool) {
            let pendientes = cerrojo.withLock {
                cerrado = !si
                defer { if si { esperas.removeAll() } }
                return si ? esperas : []
            }
            pendientes.forEach { $0.resume() }
        }

        /// Nadie espera respuesta y la última hace un rato que llegó: lo que se pregunta a partir de otra ya habría salido.
        var callado: Bool { cerrojo.withLock { enCurso == 0 && ultima.duration(to: .now) > .milliseconds(400) } }

        /// Lo apuntado desde la última vez.
        func recoger() -> [String] {
            cerrojo.withLock {
                defer { ordenes.removeAll() }
                return ordenes
            }
        }
    }

    private struct Visita {
        let montajes: Int
        let consultas: [String]
        let ventana: Int
        let indicadores: [String]
    }

    private func visitar(_ seccion: Seccion, _ entorno: CapturasInterfazTests.Entorno, _ contador: Contador,
                         _ escena: EscenaArbol) async throws -> Visita {
        // Se sale antes a otra: entrar en la que ya está abierta no la monta.
        let otra = seccion.id == "favoritos" ? "x" : "favoritos"
        entorno.estado.seleccionar(try #require(Seccion.todasPorId[otra]))
        // La que sale sigue viva mientras dura su salida, y volver antes la aprovecha sin montarla de nuevo.
        try await escena.asentar(20)
        _ = await esperarConPlazo(plazo: .seconds(60)) { contador.callado }
        _ = contador.recoger()
        let (montajes, ventana, indicadores) = (SondaFluidez.montajes[seccion.id] ?? 0, SondaFluidez.ventana, SondaFluidez.esqueletosVistos)
        contador.contestar(false)
        entorno.estado.seleccionar(seccion)
        try await escena.asentar(3)
        let evaluaciones = SondaFluidez.ventana - ventana
        contador.contestar(true)
        // Las consultas encadenadas salen cuando llega la anterior. Con el Mac cargado, unas vueltas fijas no bastaban: la
        // que se retrasaba se apuntaba a la visita siguiente, como si volver repitiera consultas.
        try await escena.asentar(12)
        #expect(await esperarConPlazo(plazo: .seconds(60)) { contador.callado }, "la sección no deja de preguntar")
        try await escena.asentar(3)
        return Visita(montajes: (SondaFluidez.montajes[seccion.id] ?? 0) - montajes, consultas: contador.recoger(),
                      ventana: evaluaciones, indicadores: Array(SondaFluidez.ultimos.suffix(SondaFluidez.esqueletosVistos - indicadores)))
    }

    @Test("Abrir una sección la monta una vez, no repite consultas y al volver enseña lo que ya había",
          arguments: Seccion.todas.map(\.id))
    func presupuesto(_ id: String) async throws {
        let seccion = try #require(Seccion.todasPorId[id])
        let maximo = try #require(Self.consultas[id], "«\(id)» no tiene presupuesto: mide lo que cuesta y apúntalo")
        let temporal = FileManager.default.temporaryDirectory
            .appendingPathComponent("presupuesto-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        // «Enseguida» no depende de lo que tarde la prueba en ir y volver.
        let vigencia = LecturaAlEntrar.vigencia
        LecturaAlEntrar.vigencia = .seconds(3_600)
        defer {
            LecturaAlEntrar.vigencia = vigencia
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        let contador = Contador(try RespuestasDeMuestra(locale: Locale(identifier: "es")))
        let servicio = LecturasEnVuelo(contador, ventana: .seconds(3_600))
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal, ejecutor: servicio)
        // La muestra de Almacenamiento se está volviendo a medir, y eso se pregunta cada dos segundos mientras dure: en un
        // Mac lento caía en la vuelta y parecía otra lectura al entrar.
        entorno.almacen.pausaRecalculoAlmacenamiento = .seconds(3_600)
        entorno.almacen.inventario.valor = nil
        entorno.almacen.inventario.fase = .cargando
        entorno.almacen.origenRecomendados = OrigenRecomendados(
            lector: LectorRecomendadosDoble(valor: nil, fallo: nil), senales: nil, directorio: temporal)
        // La ventana se abre en una sección que no pregunta nada: lo de Inicio no se apunta a las demás.
        entorno.estado.seleccionar(try #require(Seccion.todasPorId["favoritos"]))
        let explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: servicio))
        let escena = EscenaArbol(entorno.raiz { ShellView(estado: entorno.estado).environment(explorador) }, ancho: 1_280, alto: 860)
        defer { escena.cerrar() }

        let primera = try await visitar(seccion, entorno, contador, escena)
        #expect(primera.montajes == 1, "la sección se ha montado \(primera.montajes) veces")
        let repetidas = Dictionary(grouping: primera.consultas, by: \.self).filter { $0.value.count > 1 }.keys.sorted()
            .filter { !Self.dosVeces[id, default: []].contains($0) }
        #expect(repetidas.isEmpty, "consultas repetidas al entrar: \(repetidas)")
        #expect(primera.consultas.count <= maximo, "\(primera.consultas.count) consultas: \(primera.consultas)")
        #expect(primera.ventana <= Self.evaluacionesDeVentana, "la ventana se ha evaluado \(primera.ventana) veces")

        let vuelta = try await visitar(seccion, entorno, contador, escena)
        #expect(vuelta.montajes == 1)
        #expect(vuelta.consultas.count <= Self.alVolver[id, default: 0], "al volver enseguida repite: \(vuelta.consultas)")
        #expect(vuelta.indicadores.isEmpty, "al volver enseña indicadores de carga sobre datos ya vistos: \(vuelta.indicadores)")
        #expect(vuelta.ventana <= Self.evaluacionesDeVentana)
    }
}
