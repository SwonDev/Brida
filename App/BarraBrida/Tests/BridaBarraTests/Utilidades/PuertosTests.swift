import Darwin
import Foundation
import Synchronization
import Testing
@testable import BarraBrida

@Suite("Puertos", .estadoDePruebaPropio)
@MainActor
struct PuertosTests {
    /// Lo que se ve en cada momento lo pone la prueba.
    final class FuenteFalsa: FuentePuertos {
        struct Estado { var lista: [EscuchaPuerto]; var lecturas = 0; var sinPuertos: [Int32: EscuchaPuerto] = [:] }
        let estado: Mutex<Estado>
        init(_ lista: [EscuchaPuerto]) { estado = Mutex(Estado(lista: lista)) }
        func leer() -> [EscuchaPuerto] { estado.withLock { $0.lecturas += 1; return $0.lista } }
        func programa(_ pid: Int32) -> EscuchaPuerto? { estado.withLock { datos in datos.lista.first { $0.pid == pid } ?? datos.sinPuertos[pid] } }
        var lecturas: Int { estado.withLock(\.lecturas) }
        func poner(_ lista: [EscuchaPuerto]) { estado.withLock { $0.lista = lista } }
    }

    @MainActor
    final class ControlFalso: ControlPuertos {
        var abrirResultado = true
        var abiertos: [Int] = []
        var cierre = ResultadoCierre.pedido
        var cerrados: [EscuchaPuerto] = []
        var apps: Set<Int32> = []
        var alCerrar: (EscuchaPuerto) -> Void = { _ in }
        func abrir(_ escucha: EscuchaPuerto) -> Bool {
            abiertos.append(escucha.puerto)
            return abrirResultado
        }
        func esApp(_ pid: Int32) -> Bool { apps.contains(pid) }
        func cerrar(_ escucha: EscuchaPuerto) -> ResultadoCierre {
            cerrados.append(escucha)
            alCerrar(escucha)
            return cierre
        }
    }

    nonisolated private func escucha(_ puerto: Int, pid: Int32 = 2001, nombre: String = "node", ruta: String = "/usr/local/bin/node", direccion: String = "127.0.0.1",
                                     uid: UInt32 = getuid(), inicio: Int64? = 100, ascendientes: [Int32] = []) -> EscuchaPuerto {
        EscuchaPuerto(puerto: puerto, pid: pid, nombre: nombre, ruta: ruta, direccion: direccion, uid: uid, inicio: inicio, ascendientes: ascendientes)
    }

    nonisolated private func guarda(servicios: Set<Int> = []) -> GuardaPuertos {
        GuardaPuertos(uid: getuid(), protegidos: ProtegidosBrida(servicios: servicios), carpetas: ["/Users/ana/Brida"], pidPropio: 999_999)
    }

    // MARK: Guarda

    @Test("Lo propio se puede cerrar; lo de Brida, lo de macOS y lo que no se identifica no")
    func clases() {
        func clase(_ una: EscuchaPuerto) -> ClaseEscucha? { guarda(servicios: [9111]).clases([una])[una.pid] }
        #expect(clase(escucha(3000)) == .privado)
        #expect(clase(escucha(3000, ruta: "/Applications/Safari.app/Contents/MacOS/Safari")) == .privado)
        #expect(clase(escucha(80)) == .privado, "un servidor tuyo en el 80 es tuyo")
        for puerto in [8815, 8737, 9111, 8745, 10_100, 28_815, 29_111] { #expect(clase(escucha(puerto)) == .deBrida, "\(puerto)") }
        #expect(clase(escucha(5000, ruta: "/Applications/Brida.app/Contents/MacOS/Brida")) == .deBrida)
        #expect(clase(escucha(31_000, ruta: "/Users/ana/Brida/AI/runtimes/comfyui/bin/python3")) == .deBrida, "un motor en un puerto libre cualquiera")
        #expect(clase(escucha(31_000, ruta: "/Users/ana/Brida-mia/bin/servidor")) == .privado)
        #expect(clase(escucha(3000, pid: 999_999)) == .deBrida, "la propia barra")
        #expect(clase(escucha(3000, uid: 0)) == .delSistema, "de otra cuenta")
        #expect(clase(escucha(3000, pid: 1)) == .delSistema)
        for ruta in ["/usr/sbin/sshd", "/System/Library/CoreServices/algo", "/Library/Apple/System/Library/algo"] { #expect(clase(escucha(3000, ruta: ruta)) == .delSistema) }
        #expect(clase(escucha(3000, ruta: "")) == .sinIdentificar)
        #expect(clase(escucha(3000, inicio: nil)) == .sinIdentificar, "sin saber cuándo empezó no se puede comprobar que sea el mismo")
    }

    @Test("Si no se sabe qué carpetas son de Brida, no se puede cerrar ningún programa")
    func sinCarpetas() {
        let guarda = GuardaPuertos(uid: getuid(), protegidos: ProtegidosBrida(), carpetas: nil, pidPropio: 999_999)
        #expect(guarda.clases([escucha(3000, pid: 60), escucha(8811, pid: 61)]) == [60: .sinComprobar, 61: .deBrida])
    }

    @Test("Con un puerto de Brida, todos los de ese programa y los de quien arranque son de Brida")
    func clasePorPrograma() {
        let clases = guarda().clases([escucha(8811, pid: 50), escucha(55_001, pid: 50), escucha(55_002, pid: 51, ascendientes: [50, 7]),
                                      escucha(55_003, pid: 52, ascendientes: [7])])
        #expect(clases == [50: .deBrida, 51: .deBrida, 52: .privado])
    }

    @Test("Los puertos fijos y los servicios apuntados de Brida")
    func protegidos() {
        let fijos = ProtegidosBrida.fijosDeBrida
        for puerto in [8737, 8740, 8759, 8790, 8801, 8920, 8949, 10_100] { #expect(fijos.contains(puerto), "\(puerto)") }
        for puerto in [8802, 8919, 8950] { #expect(!fijos.contains(puerto), "\(puerto)") }
        #expect(ProtegidosBrida.rangoDeBrida == 8810...8889)
        #expect(ProtegidosBrida.rango(deGestor: Data(#"{"puertos_rango":[9000,9010]}"#.utf8)) == 9000...9010)
        #expect(ProtegidosBrida.rango(deGestor: Data(#"{"puertos_rango":[9000]}"#.utf8)) == nil)
        #expect(ProtegidosBrida.rango(deGestor: Data(#"{"puertos_rango":[9010,9000]}"#.utf8)) == nil)
        #expect(ProtegidosBrida.rango(deGestor: Data(#"{"puertos_rango":[80,65536]}"#.utf8)) == nil)
        #expect(ProtegidosBrida.rango(deGestor: Data("roto".utf8)) == nil)
        let servicios = ProtegidosBrida.servicios(deServicios: Data(#"{"a":{"puerto":8811},"b":{"puerto":"9001"},"c":{"puerto":80},"d":{}}"#.utf8))
        #expect(servicios == [8811, 9001])
        let instancias = ProtegidosBrida.instancias(deInstancias: Data(#"{"mcode":{"puerto":8790,"backend":8791}}"#.utf8))
        #expect(instancias == [8790, 8791])
    }

    @Test("Se leen los archivos de Brida y, si faltan o no se entienden, mandan los de fábrica")
    func leerProtegidos() throws {
        let carpeta = CarpetaDePrueba()
        try FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        try Data(#"{"puertos_rango":[9000,9010]}"#.utf8).write(to: carpeta.url.appendingPathComponent("gestor.json"))
        try Data(#"{"a":{"puerto":9111},"b":{"puerto":"9001"},"c":{"puerto":80}}"#.utf8).write(to: carpeta.url.appendingPathComponent("servicios.json"))
        try Data(#"{"mcode":{"puerto":8790,"backend":8791}}"#.utf8).write(to: carpeta.url.appendingPathComponent("instancias.json"))
        let leidos = ProtegidosBrida.leer(carpeta: carpeta.url)
        #expect(leidos.rango == 9000...9010)
        #expect(leidos.servicios == [9111, 9001, 8790, 8791])
        #expect(leidos.contiene(9005) && leidos.contiene(9111) && leidos.contiene(8737))
        #expect(leidos.contiene(29_005), "el puerto del motor, 20.000 por encima")
        #expect(!leidos.contiene(8815), "el rango de fábrica se sustituye por el configurado")
        let vacia = CarpetaDePrueba()
        let fabrica = ProtegidosBrida.leer(carpeta: vacia.url)
        #expect(fabrica.rango == 8810...8889 && fabrica.servicios.isEmpty && fabrica.contiene(8820))
        try FileManager.default.createDirectory(at: vacia.url, withIntermediateDirectories: true)
        try Data("roto".utf8).write(to: vacia.url.appendingPathComponent("gestor.json"))
        #expect(ProtegidosBrida.leer(carpeta: vacia.url).rango == 8810...8889)
    }

    // MARK: Lectura real

    @Test("La lectura real encuentra el puerto de un socket que escucha en este proceso")
    func escaneoReal() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var direccion = sockaddr_in()
        direccion.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        direccion.sin_family = sa_family_t(AF_INET)
        direccion.sin_port = 0
        direccion.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let unido = withUnsafePointer(to: &direccion) { puntero in
            puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(unido == 0)
        try #require(listen(fd, 4) == 0)
        var asignada = sockaddr_in()
        var largo = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nombre = withUnsafeMutablePointer(to: &asignada) { puntero in
            puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &largo) }
        }
        try #require(nombre == 0)
        let puerto = Int(UInt16(bigEndian: asignada.sin_port))
        let escuchas = EscaneoPuertos().leer()
        let mia = escuchas.first { $0.puerto == puerto && $0.pid == getpid() }
        #expect(mia != nil, "no aparece el puerto \(puerto) de este proceso")
        #expect(mia?.direccion == "127.0.0.1")
        #expect(mia?.uid == getuid())
        #expect(mia?.inicio != nil)
        #expect(mia?.ascendientes.first == getppid())
        #expect(escuchas.allSatisfy { (1...65_535).contains($0.puerto) })
        let programa = try #require(EscaneoPuertos().programa(getpid())), escuchado = try #require(mia)
        #expect(programa.esElMismo(que: escuchado))
        #expect(EscaneoPuertos().programa(99_999_999) == nil)
    }

    @Test("Si escucha en este Mac y en todas las redes, se dice lo más expuesto")
    func escuchaExpuesta() throws {
        func abrir(_ direccion: String, _ puerto: in_port_t) throws -> (Int32, in_port_t) {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            var si: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &si, socklen_t(MemoryLayout<Int32>.size))
            var datos = sockaddr_in()
            datos.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            datos.sin_family = sa_family_t(AF_INET)
            datos.sin_port = puerto
            datos.sin_addr = in_addr(s_addr: inet_addr(direccion))
            var largo = socklen_t(MemoryLayout<sockaddr_in>.size)
            let bien = withUnsafeMutablePointer(to: &datos) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, largo) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &largo) == 0 }
            }
            try #require(bien)
            return (fd, datos.sin_port)
        }
        let (local, puerto) = try abrir("127.0.0.1", 0)
        defer { close(local) }
        let mio = Int(UInt16(bigEndian: puerto))
        func vista() -> EscuchaPuerto? { EscaneoPuertos().leer().first { $0.puerto == mio && $0.pid == getpid() } }
        #expect(vista()?.esTodas == false)
        let (todas, _) = try abrir("0.0.0.0", puerto)
        defer { close(todas) }
        #expect(vista()?.esTodas == true)
    }

    @Test("El cierre real termina un proceso de la prueba, y solo si sigue siendo el mismo programa")
    func cierreReal() async throws {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/bin/sleep")
        proceso.arguments = ["30"]
        try proceso.run()
        defer { if proceso.isRunning { proceso.terminate() } }
        let visto = try #require(EscaneoPuertos().programa(proceso.processIdentifier))
        func con(ruta: String? = nil, uid: UInt32? = nil, inicio: Int64?) -> EscuchaPuerto {
            EscuchaPuerto(puerto: 65_534, pid: visto.pid, nombre: visto.nombre, ruta: ruta ?? visto.ruta, direccion: "*", uid: uid ?? visto.uid, inicio: inicio)
        }
        var senales: [Int32] = []
        let control = ControlPuertosSistema(terminarApp: { _ in nil }, senal: { pid, sig in senales.append(sig); return kill(pid, sig) })
        let inicio = try #require(visto.inicio)
        // Un PID reciclado, otro programa en el mismo proceso, otra cuenta y uno del que no se sabe cuándo empezó.
        for otro in [con(inicio: inicio + 1), con(ruta: "/bin/otro", inicio: inicio), con(uid: 0, inicio: inicio), con(inicio: nil)] {
            #expect(control.cerrar(otro) == .cambioDeProceso)
        }
        #expect(proceso.isRunning && senales.isEmpty)
        #expect(control.cerrar(con(inicio: inicio)) == .pedido)
        #expect(senales == [SIGTERM])
        for _ in 0..<60 where proceso.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(!proceso.isRunning)
        #expect(control.cerrar(con(inicio: inicio)) == .yaNoEstaba)
    }

    @Test("Una app que no quiere cerrarse no recibe una señal, y los fallos se distinguen")
    func controlSistema() {
        let mio = escucha(4242, pid: 70)
        func cierre(app: Bool?, error: Int32 = 0) -> (ResultadoCierre, Bool) {
            var senal = false
            let control = ControlPuertosSistema(fuente: FuenteFalsa([mio]), terminarApp: { _ in app },
                                                senal: { _, _ in senal = true; errno = error; return error == 0 ? 0 : -1 })
            return (control.cerrar(mio), senal)
        }
        #expect(cierre(app: true) == (.pedido, false))
        #expect(cierre(app: false) == (.rechazado, false))
        #expect(cierre(app: nil) == (.pedido, true))
        #expect(cierre(app: nil, error: EPERM).0 == .sinPermiso)
        #expect(cierre(app: nil, error: ESRCH).0 == .yaNoEstaba)
        #expect(cierre(app: nil, error: EINVAL).0 == .fallo(String(cString: strerror(EINVAL))))
    }

    @Test("Se abre en la dirección en la que contesta", arguments: [
        ("*", "http://localhost:8080"), ("127.0.0.1", "http://localhost:8080"), ("::1", "http://localhost:8080"), ("192.168.1.9", "http://192.168.1.9:8080"),
        ("fd00::9", "http://[fd00::9]:8080"),
    ])
    func direccionParaAbrir(direccion: String, esperada: String) {
        #expect(ControlPuertosSistema.url(escucha(8080, direccion: direccion))?.absoluteString == esperada)
        #expect(ControlPuertosSistema.url(escucha(0)) == nil && ControlPuertosSistema.url(escucha(70_000)) == nil)
    }

    // MARK: Utilidad

    private func montar(_ lista: [EscuchaPuerto]) async -> (utilidad: UtilidadPuertos, fuente: FuenteFalsa, control: ControlFalso, brida: PuertosDeBrida, preguntas: Preguntas) {
        let fuente = FuenteFalsa(lista), control = ControlFalso(), brida = PuertosDeBrida(), preguntas = Preguntas()
        let utilidad = UtilidadPuertos(fuente: fuente, guarda: { guarda(servicios: brida.puertos.withLock { $0 }) }, control: control, espera: .milliseconds(60),
                                       preguntar: { preguntas.hechas.append($0) })
        utilidad.arrancar()
        await utilidad.esperarEscaneo()
        return (utilidad, fuente, control, brida, preguntas)
    }

    final class PuertosDeBrida: Sendable { let puertos = Mutex<Set<Int>>([]) }
    final class Preguntas { var hechas: [PreguntaUtilidad] = [] }

    @Test("Se cierra con confirmación, y lo protegido ni se pregunta")
    func utilidad() async throws {
        let node = escucha(8080, pid: 60), node2 = escucha(8081, pid: 60), postgres = escucha(5432, pid: 61, nombre: "postgres", direccion: "*")
        let brida = escucha(8811, pid: 62), sistema = escucha(22, pid: 1, uid: 0)
        let (utilidad, fuente, control, _, preguntas) = await montar([postgres, brida, node2, node, sistema])
        #expect(utilidad.escuchas?.map(\.puerto) == [22, 5432, 8080, 8081, 8811])
        #expect(utilidad.estado == TextosPuertos.t("puertos.estado.escuchas", 5) && utilidad.tono == .activo)

        utilidad.abrir(postgres)
        #expect(control.abiertos == [5432] && utilidad.nota == TextosPuertos.t("puertos.nota.abierto", 5432))
        control.abrirResultado = false
        utilidad.abrir(postgres)
        #expect(utilidad.nota == nil && utilidad.fallo == TextosPuertos.t("puertos.fallo.abrir", 5432))

        utilidad.pedirCerrar(brida)
        #expect(utilidad.fallo == TextosPuertos.t("puertos.protegido.brida"))
        utilidad.pedirCerrar(sistema)
        #expect(utilidad.fallo == TextosPuertos.t("puertos.protegido.sistema"))
        #expect(preguntas.hechas.isEmpty)

        // Dos puertos: se dicen los dos, y que no pregunta. Una app sí pregunta.
        utilidad.pedirCerrar(node)
        let pregunta = try #require(preguntas.hechas.last)
        #expect(pregunta.titulo == TextosPuertos.t("puertos.cerrar.titulo", "node") && pregunta.destructiva)
        #expect(pregunta.texto == TextosPuertos.t("puertos.cerrar.texto.varios", "8080, 8081") + " " + TextosPuertos.t("puertos.cerrar.programa"))
        control.apps = [61]
        utilidad.pedirCerrar(postgres)
        #expect(preguntas.hechas.last?.texto == TextosPuertos.t("puertos.cerrar.texto", "5432") + " " + TextosPuertos.t("puertos.cerrar.app"))
        #expect(control.cerrados.isEmpty)

        control.alCerrar = { _ in fuente.poner([postgres, brida, sistema]) }
        pregunta.aceptar()
        #expect(utilidad.cerrando)
        await utilidad.esperarEscaneo()
        #expect(control.cerrados == [node] && !utilidad.cerrando)
        #expect(utilidad.escuchas?.map(\.puerto) == [22, 5432, 8811])
        #expect(utilidad.nota == TextosPuertos.t("puertos.nota.cerrado", "node") && utilidad.fallo == nil)
    }

    @Test("Si el programa sigue abierto se dice, y no desaparece de la lista")
    func noSeCierra() async {
        let node = escucha(8080)
        let (utilidad, _, control, _, preguntas) = await montar([node])
        utilidad.pedirCerrar(node)
        preguntas.hechas.last?.aceptar()
        await utilidad.esperarEscaneo()
        #expect(utilidad.nota == TextosPuertos.t("puertos.nota.sigue", "node") && utilidad.escuchas == [node])
        for (cierre, texto) in [(ResultadoCierre.rechazado, TextosPuertos.t("puertos.fallo.cerrar", "node")), (.sinPermiso, TextosPuertos.t("puertos.fallo.permiso", "node")),
                                (.cambioDeProceso, TextosPuertos.t("puertos.fallo.cambio", "node")), (.fallo("motivo"), TextosPuertos.t("puertos.fallo.cerrar.detalle", "node", "motivo"))] {
            control.cierre = cierre
            utilidad.pedirCerrar(node)
            preguntas.hechas.last?.aceptar()
            await utilidad.esperarEscaneo()
            #expect(utilidad.fallo == texto && utilidad.nota == nil && utilidad.escuchas == [node])
        }
    }

    @Test("Lo que cambia entre preguntar y aceptar impide el cierre")
    func cambiaMientrasSePregunta() async {
        let visto = escucha(8080, pid: 60)
        func aceptar(tras cambio: (FuenteFalsa, PuertosDeBrida) -> Void) async -> (cerrados: Int, texto: String?) {
            let (utilidad, fuente, control, brida, preguntas) = await montar([visto])
            utilidad.pedirCerrar(visto)
            cambio(fuente, brida)
            preguntas.hechas.last?.aceptar()
            await utilidad.esperarEscaneo()
            return (control.cerrados.count, utilidad.fallo ?? utilidad.nota)
        }
        let cambio = TextosPuertos.t("puertos.fallo.cambio", "node"), yaNo = TextosPuertos.t("puertos.nota.ya-no-escucha", "node", 8080)
        let deBrida = TextosPuertos.t("puertos.protegido.brida")
        #expect(await aceptar { fuente, _ in fuente.poner([escucha(8080, pid: 60, inicio: 900)]) } == (0, cambio), "el PID es de otro proceso")
        #expect(await aceptar { fuente, _ in fuente.poner([escucha(8080, pid: 60, ruta: "/usr/local/bin/otro")]) } == (0, cambio), "el proceso es otro programa")
        #expect(await aceptar { fuente, _ in fuente.poner([escucha(8081, pid: 60)]) } == (0, yaNo), "sigue abierto, pero ya no escucha ahí")
        #expect(await aceptar { fuente, _ in fuente.poner([]) } == (0, yaNo))
        #expect(await aceptar { _, brida in brida.puertos.withLock { $0 = [8080] } } == (0, deBrida), "Brida ha apuntado ese puerto después")
        #expect(await aceptar { fuente, _ in fuente.poner([visto, escucha(8811, pid: 60)]) } == (0, deBrida), "ahora tiene también un puerto de Brida")
    }

    @Test("Solo se lee al arrancar, al abrir la pantalla y al refrescar; parar descarta lo que llegue tarde")
    func vida() async {
        let (utilidad, fuente, control, _, preguntas) = await montar([escucha(8080)])
        #expect(fuente.lecturas == 1)
        utilidad.mirar(.fila)
        utilidad.mirar(.nadie)
        utilidad.pasada()
        await utilidad.esperarEscaneo()
        #expect(fuente.lecturas == 1)
        utilidad.mirar(.pantalla)
        await utilidad.esperarEscaneo()
        #expect(fuente.lecturas == 2)
        utilidad.pedirCerrar(escucha(8080))
        utilidad.parar()
        preguntas.hechas.last?.aceptar()
        utilidad.refrescar()
        utilidad.mirar(.pantalla)
        await utilidad.esperarEscaneo()
        #expect(fuente.lecturas == 2 && utilidad.escuchas == nil && control.cerrados.isEmpty)
        #expect(utilidad.nota == nil && utilidad.fallo == nil && utilidad.tono == .desconocido)
    }

    @Test("Los textos están en los tres idiomas y con sus plurales")
    func textos() {
        let es = Locale(identifier: "es"), en = Locale(identifier: "en"), zh = Locale(identifier: "zh-Hans")
        #expect(TextosPuertos.t("puertos.estado.escuchas", 1, locale: es) == "1 puerto en uso")
        #expect(TextosPuertos.t("puertos.estado.escuchas", 3, locale: es) == "3 puertos en uso")
        #expect(TextosPuertos.t("puertos.estado.escuchas", 1, locale: en) == "1 port in use")
        #expect(TextosPuertos.t("puertos.estado.escuchas", 3, locale: en) == "3 ports in use")
        #expect(TextosPuertos.t("puertos.estado.escuchas", 2, locale: zh) == "2 个端口使用中")
        #expect(TextosPuertos.t("puertos.cerrar.titulo", "node", locale: en) == "Quit “node”?")
        #expect(TextosPuertos.t("puertos.direccion.todas", locale: zh) == "这台 Mac 的所有网络")
        #expect(escucha(8080, direccion: "::ffff:127.0.0.1").direccionLegible == "127.0.0.1")
        #expect(escucha(8080, direccion: "*").esTodas)
    }
}
