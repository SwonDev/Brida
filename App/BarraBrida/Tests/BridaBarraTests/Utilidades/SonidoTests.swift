import Foundation
import Testing
@testable import BarraBrida

@Suite("El volumen de cada app", .estadoDePruebaPropio)
@MainActor
struct SonidoTests {
    @MainActor
    final class MezclaFalsa: MezclaAudio {
        let app: String, salida: String, probado: Bool
        let avisar: @MainActor (FaseMezcla) -> Void
        var ganancia: Float
        var procesos: [ObjetoAudio] = []
        var suena = false
        var parada = false
        init(_ app: AppSonora, _ salida: String, _ ganancia: Float, _ probado: Bool, _ avisar: @escaping @MainActor (FaseMezcla) -> Void) {
            self.app = app.id; self.salida = salida; self.ganancia = ganancia; self.probado = probado; self.avisar = avisar
        }
        func seguir(_ procesos: [ObjetoAudio]) { self.procesos = procesos }
        func sonando(_ si: Bool) { suena = si }
        func parar() { parada = true }
    }

    @MainActor
    final class MacFalso: SonidoMac {
        var alCambiar: (() -> Void)?
        var vigilando = false
        var salidas = [AparatoAudio(id: "altavoces", nombre: "Altavoces"), AparatoAudio(id: "cascos", nombre: "Cascos")]
        var entradas: [AparatoAudio] = []
        var salida: String? = "altavoces"
        var entrada: String?
        var volumen: Float? = 0.4
        var mudo: Bool? = false
        var sonoras: [AppSonora] = []
        var mezclas: [MezclaFalsa] = []
        var vivas: [MezclaFalsa] { mezclas.filter { !$0.parada } }
        func vigilar(_ si: Bool) { vigilando = si }
        func elegirSalida(_ id: String) { salida = id; alCambiar?() }
        func elegirEntrada(_ id: String) { entrada = id }
        func ponerVolumen(_ volumen: Float) { self.volumen = volumen }
        func ponerMudo(_ si: Bool) { mudo = si }
        func apps() -> [AppSonora] { sonoras }
        func mezclar(_ app: AppSonora, salida: String, ganancia: Float, probado: Bool, alCambiar: @escaping @MainActor (FaseMezcla) -> Void) -> any MezclaAudio {
            let nueva = MezclaFalsa(app, salida, ganancia, probado, alCambiar)
            mezclas.append(nueva)
            return nueva
        }
    }

    private final class Mundo { var preguntas: [PreguntaUtilidad] = [] }
    private let carpeta = CarpetaDePrueba()
    private let mac = MacFalso()
    private let mundo = Mundo()
    private var musica: AppSonora { AppSonora(id: "com.prueba.musica", nombre: "Música", ruta: "/", procesos: [.init(id: 10)], suena: true) }
    private var navegador: AppSonora { AppSonora(id: "com.prueba.web", nombre: "Web", ruta: "/", procesos: [.init(id: 20)], suena: true) }

    private func nueva(paciencia: Duration = .seconds(60)) -> UtilidadSonido {
        let utilidad = UtilidadSonido(carpeta: carpeta.url, mac: mac, permisos: PermisosFalsos(), preguntar: { [mundo] in mundo.preguntas.append($0) }, paciencia: paciencia)
        utilidad.arrancar()
        return utilidad
    }

    /// Con la explicación del permiso ya aceptada.
    private func lista(_ apps: [AppSonora], paciencia: Duration = .seconds(60)) throws -> UtilidadSonido {
        mac.sonoras = apps
        let utilidad = nueva(paciencia: paciencia)
        utilidad.mirar(.pantalla)
        utilidad.ponerVolumen(0.5, a: apps[0])
        try #require(mundo.preguntas.last).aceptar()
        return utilidad
    }

    @Test("Lo que diga la mezcla de la salida anterior no suelta la de ahora")
    func avisoAtrasado() throws {
        let utilidad = try lista([musica])
        let vieja = try #require(mac.vivas.first)
        mac.elegirSalida("cascos")
        let nueva = try #require(mac.vivas.first)
        #expect(vieja.parada && nueva !== vieja)
        vieja.avisar(.fallo)
        #expect(utilidad.fases[musica.id] == nil)
        utilidad.parar()
        #expect(nueva.parada, "si se suelta sin pararla, la app se queda como la dejó Brida")
    }

    @Test("Encenderla no toca nada: ni escucha ni monta mezclas hasta que se mira o hay un volumen propio")
    func enReposo() throws {
        mac.sonoras = [musica]
        let utilidad = nueva()
        #expect(!mac.vigilando && mac.mezclas.isEmpty)
        utilidad.mirar(.fila)
        #expect(mac.vigilando && utilidad.volumen == 0.4 && mac.mezclas.isEmpty)
        utilidad.mirar(.nadie)
        #expect(!mac.vigilando)
    }

    @Test("Antes de que macOS pida el permiso se dice para qué, una sola vez")
    func explicacion() throws {
        mac.sonoras = [musica]
        let utilidad = nueva()
        utilidad.mirar(.pantalla)
        utilidad.ponerVolumen(0.5, a: musica)
        #expect(mundo.preguntas.count == 1 && mac.mezclas.isEmpty && utilidad.volumenes.isEmpty)
        mundo.preguntas[0].aceptar()
        #expect(mac.vivas.map(\.ganancia) == [0.5])
        utilidad.ponerVolumen(0.3, a: musica)
        #expect(mundo.preguntas.count == 1 && mac.vivas.map(\.ganancia) == [0.3])
    }

    @Test("Solo pasa por Brida la app que no va al 100 %, y al volver a él se suelta")
    func soloLaQueCambia() throws {
        let utilidad = try lista([musica, navegador])
        #expect(mac.vivas.map(\.app) == [musica.id])
        utilidad.ponerVolumen(1.02, a: musica)
        #expect(mac.vivas.isEmpty && utilidad.volumen(de: musica) == 1)
        utilidad.mirar(.nadie)
        #expect(!mac.vigilando)
    }

    @Test("Sin sonido no se tiene la salida abierta, y al volver a sonar sigue con su volumen")
    func pausas() throws {
        let utilidad = try lista([musica])
        #expect(mac.mezclas[0].suena)
        mac.sonoras[0].suena = false
        mac.alCambiar?()
        #expect(!mac.mezclas[0].suena && !mac.mezclas[0].parada)
        #expect(utilidad.apps.map(\.id) == [musica.id], "con volumen propio sigue a la vista")
        mac.sonoras[0].suena = true
        mac.sonoras[0].procesos = [.init(id: 10), .init(id: 11)]
        mac.alCambiar?()
        #expect(mac.mezclas.count == 1 && mac.mezclas[0].suena && mac.mezclas[0].procesos.count == 2)
        mac.sonoras = []
        mac.alCambiar?()
        #expect(mac.vivas.isEmpty)
    }

    @Test("Al cambiar de salida las mezclas se montan en la nueva")
    func cambioDeSalida() throws {
        let utilidad = try lista([musica])
        utilidad.elegirSalida("cascos")
        #expect(mac.vivas.map(\.salida) == ["cascos"] && utilidad.salida == "cascos")
        #expect(mac.mezclas.count == 2)
    }

    @Test("Hasta oír algo no se da por hecho el permiso; oída una, las demás se callan desde el principio")
    func permiso() async throws {
        let utilidad = try lista([musica, navegador], paciencia: .milliseconds(20))
        #expect(!mac.mezclas[0].probado)
        mac.mezclas[0].avisar(.esperando)
        for _ in 0..<500 where utilidad.sinOir.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(utilidad.sinOir == [musica.id], "suena y no llega nada: se explica")
        mac.mezclas[0].avisar(.alMando)
        #expect(utilidad.sinOir.isEmpty)
        utilidad.ponerVolumen(0.2, a: navegador)
        #expect(mac.mezclas.last?.probado == true && mac.mezclas.last?.app == navegador.id)
    }

    @Test("Si macOS no deja montarla no se insiste sola; al tocar el volumen se vuelve a probar")
    func fallo() throws {
        let utilidad = try lista([musica])
        mac.mezclas[0].avisar(.fallo)
        mac.alCambiar?()
        #expect(mac.mezclas.count == 1 && utilidad.fases[musica.id] == .fallo)
        utilidad.ponerVolumen(0.6, a: musica)
        #expect(mac.mezclas.count == 2 && utilidad.fases[musica.id] == nil)
    }

    @Test("Apagarla o cerrar la barra deja cada app como estaba; los volúmenes se recuerdan mientras esté encendida")
    func parar() throws {
        let utilidad = try lista([musica])
        utilidad.parar()
        #expect(mac.vivas.isEmpty && !mac.vigilando)
        let otra = nueva()
        #expect(mac.vigilando && mac.vivas.map(\.ganancia) == [0.5] && otra.volumen(de: musica) == 0.5)
    }

    @Test("Un archivo con valores imposibles no sube el volumen de nadie")
    func archivoRaro() throws {
        try FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        try Data(#"{"a":40,"b":-1,"c":0.7}"#.utf8).write(to: carpeta.url.appendingPathComponent("volumenes.json"))
        #expect(nueva().volumenes == ["c": 0.7])
    }

    @Test("Subir el volumen quita el silencio")
    func general() {
        let utilidad = nueva()
        utilidad.mirar(.fila)
        utilidad.callar(true)
        #expect(mac.mudo == true && utilidad.estado.contains("Altavoces"))
        utilidad.ponerVolumenGeneral(0.6)
        #expect(mac.mudo == false && mac.volumen == 0.6)
    }

    @Test("La ganancia sube sin chasquidos y lo que no cabe se redondea en vez de cortarse")
    func cuentas() {
        let entrada = [Float](repeating: 0.5, count: 200)
        var salida = [Float](repeating: 9, count: 200)
        CuentaMezcla.mezclar(entrada, canales: 2, en: &salida, canales: 2, muestras: 100, desde: 0, hasta: 1)
        #expect(salida[0] < 0.01 && abs(salida[199] - 0.5) < 0.001)
        #expect(zip(salida, salida.dropFirst(2)).allSatisfy { $1 - $0 >= 0 && $1 - $0 < 0.01 })
        #expect(CuentaMezcla.limitar(0.79) == 0.79 && CuentaMezcla.limitar(1.5) < 1 && CuentaMezcla.limitar(-9) > -1.0001)
        #expect(CuentaMezcla.limitar(1.2) > CuentaMezcla.limitar(1.1))
        // De un canal a una salida de cuatro: suena por los dos primeros y los otros no se tocan.
        var cuatro = [Float](repeating: 0, count: 8)
        CuentaMezcla.mezclar([0.2, 0.4], canales: 1, en: &cuatro, canales: 4, muestras: 2, desde: 1, hasta: 1)
        #expect(cuatro == [0.2, 0.2, 0, 0, 0.4, 0.4, 0, 0])
    }

    @Test("En este Mac se leen la salida, su volumen y las apps, sin cambiar nada")
    func deVerdad() {
        let mac = SonidoSistema()
        mac.vigilar(true)
        defer { mac.vigilar(false) }
        #expect(mac.salida == nil || mac.salidas.contains { $0.id == mac.salida })
        #expect(mac.volumen.map { (0...1).contains($0) } ?? true)
        #expect(mac.apps().allSatisfy { !$0.nombre.isEmpty && !$0.procesos.isEmpty })
    }
}
