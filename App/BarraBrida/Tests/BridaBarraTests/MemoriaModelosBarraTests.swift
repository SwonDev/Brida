import Darwin
import Foundation
import Testing
@testable import BarraBrida

@Suite("Memoria real de los modelos", .estadoDePruebaPropio)
struct MemoriaModelosBarraTests {
    private static let gib: UInt64 = 1_073_741_824

    @Test("llama.cpp suma los pesos que mapea, una sola vez aunque los abran dos servidores")
    func pesosMapeadosUnaVez() {
        let pesos: [String: UInt64] = ["/m/orca.gguf": 5 * Self.gib]
        var cuenta = CuentaMemoriaBarra(procesos: ProcesosFake(
            huellas: [10: 0.6, 11: 0.8], mapeados: [10: pesos, 11: pesos]))

        #expect(cuenta.modelo(spec("llamacpp"), pids: [10, 11]) == 6.4)
        #expect(cuenta.porServidor == [10: 5.6, 11: 5.8])
    }

    @Test("Sin permiso para leer lo mapeado valen los pesos de la ficha; sin ellos, falta el dato")
    func pesosDeLaFicha() {
        let procesos = ProcesosFake(huellas: [10: 0.6, 11: 0.8])
        var cuenta = CuentaMemoriaBarra(procesos: procesos)
        #expect(cuenta.modelo(spec("llamacpp", pesos: 5), pids: [10, 11]) == 6.4)
        #expect(cuenta.modelo(spec("llamacpp", pesos: nil), pids: [10]) == nil)
        #expect(cuenta.modelo(spec("llamacpp", pesos: 5, sinMapear: true), pids: [10]) == 0.6)
        #expect(cuenta.modelo(spec("omlx", pesos: 5), pids: [10]) == 0.6)
    }

    @Test("Un servidor sin medida deja el modelo sin total, no con la mitad")
    func servidorSinMedida() {
        var cuenta = CuentaMemoriaBarra(procesos: ProcesosFake(huellas: [10: 4]))
        #expect(cuenta.modelo(spec("omlx"), pids: [10, nil]) == nil)
        #expect(cuenta.modelo(spec("omlx"), pids: [10, 99]) == nil)
    }

    @Test("Ollama y LM Studio cuentan solo si tienen un modelo y nadie lo contó antes")
    func aplicacionesExternas() {
        let procesos = ProcesosFake(
            huellas: [10: 3, 20: 0.1, 21: 2.5, 30: 0.4, 31: 0.5, 32: 6],
            mapeados: [10: [:], 20: [:], 21: [:], 30: [:], 31: ["/m/a.gguf": 4 * Self.gib], 32: [:]],
            aplicaciones: [
                ProcesoExternoBarra(pid: 10, aplicacion: .ollama, llevaModelo: true),
                ProcesoExternoBarra(pid: 20, aplicacion: .ollama, llevaModelo: false),
                ProcesoExternoBarra(pid: 21, aplicacion: .ollama, llevaModelo: true),
                ProcesoExternoBarra(pid: 30, aplicacion: .lmStudio, llevaModelo: false),
                ProcesoExternoBarra(pid: 31, aplicacion: .lmStudio, llevaModelo: false),
                ProcesoExternoBarra(pid: 32, aplicacion: .lmStudio, llevaModelo: false),
            ])
        var cuenta = CuentaMemoriaBarra(procesos: procesos)
        #expect(cuenta.modelo(spec("ollama"), pids: [10]) == 3)

        #expect(cuenta.externos() == [
            ExternoBarra(aplicacion: .lmStudio, pids: [31, 32], ramGib: 10.5),
            ExternoBarra(aplicacion: .ollama, pids: [21], ramGib: 2.5),
        ])
    }

    @Test("Un programa ajeno cuenta desde 0,5 GB, el mismo mínimo que usa el servicio")
    func minimoDeProgramasAjenos() {
        let procesos = ProcesosFake(
            huellas: [40: 0.5, 41: 0.49], mapeados: [40: [:], 41: [:]],
            aplicaciones: [
                ProcesoExternoBarra(pid: 40, aplicacion: .ollama, llevaModelo: false),
                ProcesoExternoBarra(pid: 41, aplicacion: .ollama, llevaModelo: false),
            ])
        var cuenta = CuentaMemoriaBarra(procesos: procesos)
        #expect(CuentaMemoriaBarra.minimoExternoGib == 0.5)
        #expect(cuenta.externos().map(\.pids) == [[40]])
    }

    @Test("Un modelo de Ollama que no se deja medir queda sin dato y el total lleva ≈")
    func externoSinMedir() {
        var cuenta = CuentaMemoriaBarra(procesos: ProcesosFake(
            aplicaciones: [ProcesoExternoBarra(pid: 21, aplicacion: .ollama, llevaModelo: true)]))
        let externos = cuenta.externos()
        #expect(externos.first?.ramGib == nil)

        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea(externos: externos, fija: 12))
        #expect(indicador.textoIcono == "≈12 GB")
    }

    @Test("Unos pesos que no se dejan leer no valen cero: la fila y el total llevan ≈", arguments: [
        ProcesoExternoBarra(pid: 21, aplicacion: .ollama, llevaModelo: true),
        ProcesoExternoBarra(pid: 21, aplicacion: .lmStudio, llevaModelo: false),
    ])
    func externoConPesosIlegibles(proceso: ProcesoExternoBarra) throws {
        var cuenta = CuentaMemoriaBarra(procesos: ProcesosFake(huellas: [21: 0.6], aplicaciones: [proceso]))
        let externos = cuenta.externos()
        let fila = try #require(externos.first)
        #expect(fila.ramGib == nil && fila.minimoGib == 0.6)
        #expect(FormatoBarra.memoria(fila.ramGib, minimo: fila.minimoGib) == "≈0,6 GB")
        let estado = instantanea(externos: externos, fija: 0.2)
        #expect(IndicadorMemoriaBarra.resolver(instantanea: estado).textoIcono == "≈614 MB")
    }

    @Test("El servicio de Ollama en reposo no cuenta aunque no se deje leer")
    func servicioEnReposo() {
        var cuenta = CuentaMemoriaBarra(procesos: ProcesosFake(
            huellas: [20: 0.1], aplicaciones: [ProcesoExternoBarra(pid: 20, aplicacion: .ollama, llevaModelo: false)]))
        #expect(cuenta.externos().isEmpty)
    }

    @Test("Un proceso suelto con los pesos ilegibles conserva su huella como mínimo, sin darla por exacta")
    func sueltoConPesosIlegibles() {
        let suelto = SueltoBarra(pid: 88, ramGib: 1.2, orden: "llama-server", puertos: [8820])
        var ilegible = CuentaMemoriaBarra(procesos: ProcesosFake(huellas: [88: 1.2]))
        let medido = ilegible.suelto(suelto)
        #expect(medido.ramGib == nil && medido.minimoGib == 1.2)
        #expect(instantanea(externos: [], sueltos: [medido], fija: 0.5).ramConocida == 1.2)

        var legible = CuentaMemoriaBarra(procesos: ProcesosFake(huellas: [88: 1.2], mapeados: [88: ["/m/a.gguf": 4 * Self.gib]]))
        #expect(legible.suelto(suelto).ramGib == 5.2)
    }

    @Test("Lo que anotó el vigilante ya lleva los pesos dentro: no se suman otra vez")
    func sueltoSinContarDosVeces() {
        // Las cifras de un llama-server real: 15,8 de huella, 37,2 mapeados y 51,1 anotados.
        let suelto = SueltoBarra(pid: 88, ramGib: 51.1, orden: "llama-server", puertos: [18931])
        let pesos: [String: UInt64] = ["/m/grande.gguf": UInt64(37.2 * Double(Self.gib))]
        var cuenta = CuentaMemoriaBarra(procesos: ProcesosFake(huellas: [88: 15.8], mapeados: [88: pesos]))
        #expect(cuenta.suelto(suelto).ramGib == 53)
        var ido = CuentaMemoriaBarra(procesos: ProcesosFake(mapeados: [88: pesos]))
        #expect(ido.suelto(suelto).ramGib == 51.1)
    }

    @Test("Un servicio y un modelo que Brida está cargando no salen como abiertos fuera")
    func loSuyoNoEsAjeno() {
        let procesos = ProcesosFake(huellas: [50: 3, 51: 20, 52: 8], mapeados: [50: [:], 51: [:], 52: [:]],
                                    aplicaciones: [50, 51, 52].map { ProcesoExternoBarra(pid: $0, aplicacion: .otra("llama.cpp"), llevaModelo: true) },
                                    arboles: [10: [10, 50], 51: [51]])
        var cuenta = CuentaMemoriaBarra(procesos: procesos)
        cuenta.contar([10, 51])
        #expect(cuenta.externos() == [ExternoBarra(aplicacion: .otra("llama.cpp"), pids: [52], ramGib: 8)])
    }

    @Test("De un programa ajeno solo se dice su nombre, nunca su orden")
    func nombreDelAjeno() {
        let nombre = { (ruta: String, motor: String?, orden: [String]) in ExternoBarra.nombre(ejecutable: ruta, motor: motor, argumentos: orden) }
        #expect(nombre("/opt/x/llama-server", "llama.cpp", ["/opt/x/llama-server", "--api-key", "secreto"]) == "llama.cpp")
        #expect(nombre("/Applications/Jan.app/Contents/MacOS/Jan", nil, ["Jan"]) == "Jan")
        #expect(nombre("/opt/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python", nil, ["Python", "/a/entrena.py"]) == "entrena.py")
        #expect(nombre("/x/bin/python3", nil, ["python3", "-c", "clave = 'secreta'"]) == "python3")
    }

    @Test("Con Ollama la barra da la misma memoria que el backend")
    func paridadOllama() throws {
        struct Casos: Decodable {
            struct Proceso: Decodable {
                let pid: Int32, padre: Int32?, huella_gib: Double?, pesos_gib: [String: Double]?
            }
            struct Caso: Decodable {
                let nombre: String, servidores: [Int32], ram_gib: Double?, procesos: [Proceso]
            }
            let motor: String, casos: [Caso]
        }
        var raiz = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { raiz.deleteLastPathComponent() }
        let datos = try Data(contentsOf: raiz.appendingPathComponent(
            "backend/gestor_modelos/pruebas/fixtures/memoria_ollama.json"))
        let casos = try JSONDecoder().decode(Casos.self, from: datos)
        #expect(!casos.casos.isEmpty)
        for caso in casos.casos {
            var falso = ProcesosFake()
            for servidor in caso.servidores {
                var arbol: Set<Int32> = [servidor]
                while case let hijos = caso.procesos.filter({ $0.padre.map(arbol.contains) == true }).map(\.pid),
                      !arbol.isSuperset(of: hijos) { arbol.formUnion(hijos) }
                falso.arboles[servidor] = arbol
                let huellas = caso.procesos.filter { arbol.contains($0.pid) }.compactMap(\.huella_gib)
                falso.huellas[servidor] = huellas.isEmpty ? nil : huellas.reduce(0, +)
            }
            for proceso in caso.procesos {
                falso.mapeados[proceso.pid] = proceso.pesos_gib?.mapValues { UInt64($0 * Double(Self.gib)) }
            }
            var cuenta = CuentaMemoriaBarra(procesos: falso)
            #expect(cuenta.modelo(spec(casos.motor), pids: caso.servidores) == caso.ram_gib, "\(caso.nombre)")
        }
    }

    @Test("Con un dato que falta, la cifra nunca baja de lo que ya se midió")
    func nuncaMenosQueLoMedido() {
        let externos = [ExternoBarra(aplicacion: .ollama, pids: [1], ramGib: 40),
                        ExternoBarra(aplicacion: .lmStudio, pids: [2], ramGib: nil)]
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea(externos: externos, fija: 12))
        #expect(indicador.lecturaGib == 40)
        #expect(indicador.textoIcono == "≈40 GB")
    }

    @Test("El icono y el panel salen de la misma lectura")
    @MainActor
    func mismaCifraEnTodasPartes() {
        for ram in [6.5, nil] as [Double?] {
            let estado = instantanea(externos: [ExternoBarra(aplicacion: .ollama, pids: [1], ramGib: ram)], fija: 12)
            let indicador = IndicadorMemoriaBarra.resolver(instantanea: estado)
            let global = EstadoGlobalBarra(tono: .activo, frase: "")
            let cifra = VistazoBarra(instantanea: estado, indicador: indicador, global: global).cifra
            #expect(cifra == (ram == nil ? "≈12 GB" : "6,5 GB"))
            #expect(indicador.textoIcono == (ram == nil ? "≈12 GB" : "7 GB"))
        }
    }

    @Test("El sistema devuelve los pesos que este proceso mapea, residentes y por archivo")
    func archivoMapeadoDeVerdad() throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-pesos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let archivo = carpeta.appendingPathComponent("prueba.gguf")
        let tamano = 48 * 1_048_576
        try Data(repeating: 7, count: tamano).write(to: archivo)

        let descriptor = open(archivo.path, O_RDONLY)
        defer { close(descriptor) }
        let mapa = try #require(mmap(nil, tamano, PROT_READ, MAP_SHARED, descriptor, 0))
        defer { munmap(mapa, tamano) }
        var suma = 0
        for posicion in stride(from: 0, to: tamano, by: 4_096) {
            suma += Int(mapa.load(fromByteOffset: posicion, as: UInt8.self))
        }
        #expect(suma > 0)

        let medidos = try #require(ProcesosSistemaBarra(entorno: [:]).pesosMapeados(getpid()))
        let bytes = medidos.first { $0.key.hasSuffix(carpeta.lastPathComponent + "/prueba.gguf") }?.value
        #expect(bytes == UInt64(tamano))
        #expect(medidos.keys.allSatisfy(PesosMapeados.esArchivoDePesos))
    }

    @Test("Los pesos de la caché de Hugging Face cuentan aunque su archivo no diga que es un GGUF", arguments: [
        ("/m/hub/blobs/02/\(String(repeating: "0a", count: 32))", true),
        ("/m/models--o--r/blobs/\(String(repeating: "c", count: 64))", true),
        ("/m/.ollama/models/blobs/sha256-abc", true), ("/m/a.GGUF", true),
        ("/m/models--o--r/blobs/\(String(repeating: "c", count: 40))", false),
        ("/m/otra/\(String(repeating: "c", count: 64))", false), ("/usr/share/icu/icudt78l.dat", false),
    ])
    func archivoDePesos(ruta: String, vale: Bool) {
        #expect(PesosMapeados.esArchivoDePesos(ruta) == vale)
    }

    @Test("Se listan todos los procesos del Mac, no solo una parte")
    func todosLosProcesos() {
        let pids = ProcesosSistemaBarra(entorno: [:]).todosLosPids()
        #expect(pids.contains(getpid()))
        #expect(pids.contains(1))
        #expect(Set(pids).count > Int(proc_listallpids(nil, 0)) / 2)
    }

    @Test("Cada ejecutable se reconoce por su aplicación", arguments: [
        ("/Applications/Ollama.app/Contents/Resources/ollama", ExternoBarra.Aplicacion.ollama),
        ("/opt/homebrew/bin/ollama", .ollama),
        ("/Applications/LM Studio.app/Contents/MacOS/LM Studio", .lmStudio),
        ("/home/.lmstudio/extensions/backends/llama/node", .lmStudio),
        ("/usr/bin/ollama-ajeno", nil),
    ] as [(String, ExternoBarra.Aplicacion?)])
    func aplicacionPorRuta(ruta: String, esperada: ExternoBarra.Aplicacion?) {
        #expect(ExternoBarra.Aplicacion.de(ejecutable: ruta) == esperada)
    }

    private func spec(_ motor: String, pesos: Double? = 5, sinMapear: Bool = false) -> SpecBarra {
        SpecBarra(id: "orca", motor: motor, motorElegido: nil, puerto: nil, servicio: nil, contexto: nil,
                  contextoMax: nil, vision: false, pesosGib: pesos, kvKibPorToken: nil, razonamientoDefecto: nil,
                  razonamientoForzar: false, plantillaRazonamiento: [:], motores: [motor], medir: true,
                  tokSMedido: nil, sinMapear: sinMapear)
    }

    private func instantanea(externos: [ExternoBarra], sueltos: [SueltoBarra] = [], fija: Double) -> InstantaneaBarra {
        var resultado = InstantaneaBarra(
            capturado: Date(timeIntervalSince1970: 0), modelos: [], sueltos: sueltos,
            wiredGib: fija, ramTotalGib: 128, descargas: [], avisos: [], historialAvisos: [],
            detectados: [], modelosImagen: [],
            cuentas: [], discoLibreGib: nil, discoTotalGib: nil,
            actualizandoMotores: false, vigilanteUltima: nil)
        resultado.externos = externos
        return resultado
    }
}
