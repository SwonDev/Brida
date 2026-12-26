//
//  EnlacesBridaTests — parser puro de enlaces brida://
//
//  Casos válidos, rechazos con motivos y un fuzz determinista: nunca debe
//  lanzarse ni devolver un motivo vacío.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Enlaces brida://", .estadoDePruebaPropio)
@MainActor
struct EnlaceBridaTests {

    // MARK: casos válidos

    @Test("Secciones válidas")
    func seccionesValidas() {
        for seccionEsperada in Seccion.todas {
            let id = seccionEsperada.id
            let destino = EnlaceBrida.parsear("brida://seccion/\(id)")
            guard case .success(let destino) = destino,
                  case .seccion(let seccion) = destino else {
                Issue.record("se esperaba .seccion(\(id)), llegó \(destino)")
                continue
            }
            #expect(seccion.id == id)
        }
    }

    @Test("Modelo válido")
    func modeloValido() {
        let destino = EnlaceBrida.parsear("brida://modelo/inkling-2-mini")
        guard case .success(let destino) = destino,
              case .modelo(let id) = destino else {
            Issue.record("se esperaba .modelo, llegó \(destino)")
            return
        }
        #expect(id == "inkling-2-mini")

        let conPuntos = EnlaceBrida.parsear("brida://modelo/qwen3.5-0.8b")
        guard case .success(let destino2) = conPuntos,
              case .modelo(let id2) = destino2 else {
            Issue.record("se esperaba .modelo, llegó \(conPuntos)")
            return
        }
        #expect(id2 == "qwen3.5-0.8b")

        // Un solo caracter es un id válido.
        #expect(EnlaceBrida.parsear("brida://modelo/a") == .success(.modelo(id: "a")))
    }

    @Test("Búsqueda válida")
    func busquedaValida() {
        let destino = EnlaceBrida.parsear("brida://buscar?q=hola%20mundo")
        guard case .success(let destino) = destino,
              case .buscar(let consulta) = destino else {
            Issue.record("se esperaba .buscar, llegó \(destino)")
            return
        }
        #expect(consulta == "hola mundo")

        let acentuada = EnlaceBrida.parsear("brida://buscar?q=fabricaci%C3%B3n%20de%20im%C3%A1genes")
        guard case .success(let destino2) = acentuada,
              case .buscar(let consulta2) = destino2 else {
            Issue.record("se esperaba .buscar, llegó \(acentuada)")
            return
        }
        #expect(consulta2 == "fabricación de imágenes")

        // Espacios alrededor se recortan.
        let recortada = EnlaceBrida.parsear("brida://buscar?q=%20%20hola%20%20")
        guard case .success(let destino3) = recortada,
              case .buscar(let consulta3) = destino3 else {
            Issue.record("se esperaba .buscar, llegó \(recortada)")
            return
        }
        #expect(consulta3 == "hola")
    }

    @Test("Control de interfaz: búsqueda por sección, pestaña y comando existente")
    func controlUIValido() {
        #expect(EnlaceBrida.parsear("brida://seccion/inventario?q=GGUF%20Qwen")
                == .success(.controlUI(seccion: .inventario, consulta: "GGUF Qwen", pestana: nil)))
        #expect(EnlaceBrida.parsear("brida://seccion/galeria?pestana=video")
                == .success(.controlUI(seccion: Seccion.todasPorId["galeria"]!, consulta: nil, pestana: "video")))
        #expect(EnlaceBrida.parsear("brida://seccion/asistente?pestana=diagnostico")
                == .success(.controlUI(seccion: Seccion.todasPorId["asistente"]!, consulta: nil, pestana: "diagnostico")))
        #expect(EnlaceBrida.parsear("brida://seccion/harnesses?pestana=conectar")
                == .success(.controlUI(seccion: Seccion.todasPorId["harnesses"]!, consulta: nil, pestana: "conectar")))
        #expect(EnlaceBrida.parsear("brida://seccion/motores?pestana=benchmarks")
                == .success(.controlUI(seccion: Seccion.todasPorId["motores"]!, consulta: nil, pestana: "benchmarks")))
        #expect(EnlaceBrida.parsear("brida://seccion/motores?pestana=benchmark_audio_voz")
                == .success(.controlUI(seccion: Seccion.todasPorId["motores"]!, consulta: nil, pestana: "benchmark_audio_voz")))
        #expect(EnlaceBrida.parsear("brida://comando/ver.buscar")
                == .success(.comando(id: "ver.buscar")))
    }

    @Test("El enrutador deja el filtro pendiente para la vista que se abre")
    func enrutadorAplicaFiltroAlEntrar() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar("brida://seccion/inventario?q=GGUF", estado: estado, panel: panel)
        #expect(estado.seccion.id == "inventario")
        #expect(estado.solicitudControlUI?.consulta == "GGUF")
        #expect(estado.solicitudControlUI?.seccion == "inventario")
    }

    @Test("El permiso de los discos abre Ajustes del Sistema, y ningún otro enlace de fuera lo hace")
    func permisoDeLosDiscos() throws {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        let permiso = try #require(DestinoAviso(clave: "acceso:permiso", accion: "permiso-discos").enlace)
        var abiertos: [URL] = []
        for texto in [permiso.absoluteString, permiso.absoluteString + "x", "https://example.com"] {
            EnlaceBridaEnrutador.enrutar(texto, estado: estado, panel: panel, abrirAjustesDelSistema: { abiertos.append($0) })
        }
        #expect(abiertos == [permiso])
    }

    @Test("El enrutador conserva la pestaña validada para su vista")
    func enrutadorAplicaPestanaAlEntrar() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar(
            "brida://seccion/galeria?pestana=video", estado: estado, panel: panel)
        #expect(estado.seccion.id == "galeria")
        #expect(estado.solicitudControlUI?.seccion == "galeria")
        #expect(estado.solicitudControlUI?.pestana == "video")
    }

    @Test("El enrutador conserva un modo validado del Asistente al entrar")
    func enrutadorAplicaModoAsistenteAlEntrar() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar(
            "brida://seccion/asistente?pestana=vision", estado: estado, panel: panel)
        #expect(estado.seccion.id == "asistente")
        #expect(estado.solicitudControlUI?.seccion == "asistente")
        #expect(estado.solicitudControlUI?.pestana == "vision")
    }

    @Test("El enrutador conserva una pestaña validada de Harnesses al entrar")
    func enrutadorAplicaPestanaHarnessesAlEntrar() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar(
            "brida://seccion/harnesses?pestana=conectar", estado: estado, panel: panel)
        #expect(estado.seccion.id == "harnesses")
        #expect(estado.solicitudControlUI?.seccion == "harnesses")
        #expect(estado.solicitudControlUI?.pestana == "conectar")
    }

    @Test("El enrutador conserva la vista validada de Motores al entrar")
    func enrutadorAplicaVistaMotoresAlEntrar() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar(
            "brida://seccion/motores?pestana=benchmarks", estado: estado, panel: panel)
        #expect(estado.seccion.id == "motores")
        #expect(estado.solicitudControlUI?.seccion == "motores")
        #expect(estado.solicitudControlUI?.pestana == "benchmarks")
    }

    @Test("El enrutador conserva la subvista de benchmark validada al entrar")
    func enrutadorAplicaModalidadBenchmarkAlEntrar() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar(
            "brida://seccion/motores?pestana=benchmark_audio_voz", estado: estado, panel: panel)
        #expect(estado.seccion.id == "motores")
        #expect(estado.solicitudControlUI?.seccion == "motores")
        #expect(estado.solicitudControlUI?.pestana == "benchmark_audio_voz")
    }

    @Test("Un aviso lleva a su arreglo o a la lista de avisos; aplicar sigue siendo de la persona")
    func enrutadorResuelveAvisos() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        var arreglos: [String] = []
        EnlaceBridaEnrutador.enrutar("brida://arreglar/motor_caido:qwen4", estado: estado, panel: panel) { arreglos.append($0) }
        #expect(arreglos == ["motor_caido:qwen4"])
        EnlaceBridaEnrutador.enrutar("brida://avisos", estado: estado, panel: panel)
        #expect(estado.seccion.id == "actividad")
        #expect(estado.solicitudControlUI?.pestana == VistaActividad.pestanaAvisos)
        for malo in ["brida://arreglar", "brida://arreglar/", "brida://arreglar/sin-clave", "brida://arreglar/a:b?x=1", "brida://avisos/1"] {
            guard case .failure = EnlaceBrida.parsear(malo) else { Issue.record("\(malo) se acepta"); continue }
        }
    }

    @Test("El comando seguro de ComandosBrida abre la búsqueda")
    func enrutadorLanzaComandoExistente() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo())
        EnlaceBridaEnrutador.enrutar("brida://comando/ver.buscar", estado: estado,
                                    panel: panel, preferencias: preferencias)
        #expect(panel.abierto)
    }

    @Test("Esquema e host insensibles a mayúsculas")
    func maquinas_mayusculas_esquema() {
        #expect(EnlaceBrida.parsear("BRIDA://seccion/inicio") == .success(.seccion(Seccion.inicio)))
        #expect(EnlaceBrida.parsear("brida://SECCION/inicio") == .success(.seccion(Seccion.inicio)))
        #expect(EnlaceBrida.parsear("Brida://Buscar?q=hola") == .success(.buscar(consulta: "hola")))
    }

    // MARK: rechazos

    @Test("Entradas inválidas rechazan con motivo", arguments: [
        ("", ErrorEnlaceBrida.vacio),
        (String(repeating: "a", count: EnlaceBrida.longitudMaxima + 1), ErrorEnlaceBrida.longitudExcedida),
        ("http://seccion/inicio", ErrorEnlaceBrida.esquemaInvalido),
        ("brida:/seccion/inicio", ErrorEnlaceBrida.esquemaInvalido),
        ("brida://", ErrorEnlaceBrida.hostInvalido),
        ("brida://desconocido/inicio", ErrorEnlaceBrida.hostInvalido),
        ("brida://buscar/inicio", ErrorEnlaceBrida.rutaInvalida),
        ("brida://seccion/inicio/extra", ErrorEnlaceBrida.rutaInvalida),
        ("brida://modelo/inkling-2-mini/", ErrorEnlaceBrida.rutaInvalida),
        ("brida://seccion/", ErrorEnlaceBrida.idInvalido("")),
        ("brida://modelo/INICIO", ErrorEnlaceBrida.idInvalido("INICIO")),
        ("brida://modelo/.inn", ErrorEnlaceBrida.idInvalido(".inn")),
        ("brida://modelo/..", ErrorEnlaceBrida.idInvalido("..")),
        ("brida://modelo/\(String(repeating: "a", count: EnlaceBrida.longitudIdMaxima + 1))", ErrorEnlaceBrida.idInvalido(String(repeating: "a", count: EnlaceBrida.longitudIdMaxima + 1))),
        ("brida://seccion/inventariox", ErrorEnlaceBrida.seccionDesconocida("inventariox")),
        ("brida://seccion/inicio#frag", ErrorEnlaceBrida.fragmentoNoPermitido),
        ("brida://modelo/inkling-2-mini?ficha=x", ErrorEnlaceBrida.parametroDesconocido("ficha")),
        ("brida://seccion/inicio?q=x", ErrorEnlaceBrida.parametroDesconocido("q")),
        ("brida://seccion/inventario?pestana=video", ErrorEnlaceBrida.pestanaInvalida("video")),
        ("brida://seccion/asistente?pestana=aplicar-plan", ErrorEnlaceBrida.pestanaInvalida("aplicar-plan")),
        ("brida://seccion/harnesses?pestana=reiniciar", ErrorEnlaceBrida.pestanaInvalida("reiniciar")),
        ("brida://seccion/motores?pestana=ejecutar", ErrorEnlaceBrida.pestanaInvalida("ejecutar")),
        ("brida://seccion/motores?pestana=benchmark_ejecutar", ErrorEnlaceBrida.pestanaInvalida("benchmark_ejecutar")),
        ("brida://seccion/galeria?pestana=desconocida", ErrorEnlaceBrida.pestanaInvalida("desconocida")),
        ("brida://comando/archivo.exportar", ErrorEnlaceBrida.comandoNoPermitido("archivo.exportar")),
        ("brida://comando/ver.buscar/extra", ErrorEnlaceBrida.rutaInvalida),
        ("brida://buscar", ErrorEnlaceBrida.consultaObligatoriaFalta),
        ("brida://buscar?", ErrorEnlaceBrida.consultaObligatoriaFalta),
        ("brida://buscar?q=", ErrorEnlaceBrida.consultaInvalida),
        ("brida://buscar?q=%20%20", ErrorEnlaceBrida.consultaInvalida),
        ("brida://buscar?q=%00", ErrorEnlaceBrida.consultaInvalida),
        ("brida://buscar?q=hola%E2%80%AEmundo", ErrorEnlaceBrida.consultaInvalida),
        ("brida://buscar?q=hola%7Fmundo", ErrorEnlaceBrida.consultaInvalida),
        ("brida://buscar?q=hola%zz", ErrorEnlaceBrida.formatoQueryInvalido),
        ("brida://buscar?q=%", ErrorEnlaceBrida.formatoQueryInvalido),
        ("brida://buscar?q=hola%", ErrorEnlaceBrida.formatoQueryInvalido),
        ("brida://buscar?%65=1&q=x", ErrorEnlaceBrida.formatoQueryInvalido),
        ("brida://buscar?q=hola&", ErrorEnlaceBrida.formatoQueryInvalido),
        ("brida://buscar?x=1&q=hola", ErrorEnlaceBrida.parametroDesconocido("x")),
        ("brida://buscar?q=hola&q=mundo", ErrorEnlaceBrida.parametroRepetido("q")),
        ("brida://buscar?Q=x", ErrorEnlaceBrida.parametroDesconocido("Q")),
        ("brida://buscar?q=hola&x", ErrorEnlaceBrida.formatoQueryInvalido),
    ])
    func rechazosConocidos(caso: (String, ErrorEnlaceBrida)) {
        let (texto, errorEsperado) = caso
        let destino = EnlaceBrida.parsear(texto)
        guard case .failure(let error) = destino else {
            Issue.record("se esperaba \(errorEsperado) para «\(texto)», llegó \(destino)")
            return
        }
        #expect(error == errorEsperado)
        #expect(!error.motivo.isEmpty)
    }

    @Test("La búsqueda rechaza controles y marcas bidireccionales sin codificar")
    func controlesUnicodeEnQuery() {
        for punto in [0x007F, 0x0085, 0x061C, 0x200E, 0x202E, 0x2066, 0x206F] {
            let escalar = String(Unicode.Scalar(punto)!)
            let resultado = EnlaceBrida.parsear("brida://buscar?q=hola\(escalar)mundo")
            #expect(resultado == .failure(.consultaInvalida), "Se aceptó U+\(String(punto, radix: 16))")
        }
    }

    // MARK: fuzz determinista

    /// Generador xorshift64 fijo: el fuzz es reproducible entre ejecuciones.
    private struct XorShift64 {
        var state: UInt64
        mutating func siguiente() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        mutating func elegido<T>(_ opciones: [T]) -> T {
            opciones[Int(siguiente() % UInt64(opciones.count))]
        }
    }

    /// 2500 entradas derivadas de piezas plausibles, midiendo solo el parser.
    @Test func fuzzDeterminista() {
        var rng = XorShift64(state: 2026_11_25)

        // Piezas que mezclan la sintaxis real con mutaciones/ruido.
        let esquemas = ["brida://", "BRIDA://", "Brida://", "http://", "brida:/", "", "brida//"]
        let hosts = ["seccion", "modelo", "buscar", "SECCION", "MODELO", "BUSCAR", "", "x", "autorizado", "seccion/"]
        let rutas = ["/inicio", "/inventario", "/semantica", "/inkling-2-mini", "/qwen3.5-0.8b", "/", "/a/b", "/../x", "/.", "/...", "/ INICIO", "/inicio/", ""]
        let consultas = ["q=hola", "q=hola%20mundo", "q=fabricación%20de%20imágenes", "q=", "q=%20%20", "q=hola%20%20mundo%20", "q=a", "q=", "x=1", "q=hola&q=mundo", "q=", "q=%20", "Q=x", "q=hola%20mundo&x=1", "q=hola&q=mundo", "q=%00", "q=hola%20", "q=hola%2A"]
        let ruido = ["#", "?", "%", "%2", "%zz", "%%", "=", "&", ":", "@", " ", "\n", "\t", "ñ", "€", "x", "_", "."]

        var entradas: [String] = []
        for _ in 0..<2_500 {
            var partes: [String] = [rng.elegido(esquemas), rng.elegido(hosts)]
            if rng.siguiente() % 3 != 0 { partes.append(rng.elegido(rutas)) }
            if rng.siguiente() % 2 == 0 { partes.append("?") }
            if rng.siguiente() % 2 == 0 { partes.append(rng.elegido(consultas)) }
            if rng.siguiente() % 4 == 0 { partes.append(rng.elegido(ruido)) }
            if rng.siguiente() % 5 == 0 { partes.append(rng.elegido(ruido)) }
            let texto = partes.joined()
            entradas.append(texto)
        }

        // Cincuenta entradas largas de más de 2048 caracteres: solo el tope las rechaza.
        let largas = (0..<50).map { i -> String in
            let prefijo = "brida://modelo/"
            let relleno = String(repeating: "a", count: EnlaceBrida.longitudMaxima + 1 + i)
            return prefijo + relleno
        }
        entradas.append(contentsOf: largas)

        for texto in entradas {
            // 1. No lanza ni detiene: el parser solo devuelve un Result.
            let destino = EnlaceBrida.parsear(texto)

            // 2. Determinista: la misma entrada siempre da el mismo resultado.
            let destino2 = EnlaceBrida.parsear(texto)
            #expect(destino == destino2, "no determinista para «\(texto)»")

            // 3. Los rechazos siempre traen un motivo no vacío.
            if case .failure(let error) = destino {
                #expect(!error.motivo.isEmpty, "motivo vacío para «\(texto)»")
            }

            // 4. Ninguna entrada válida excede 2048 caracteres ni usa fragmentos.
            if case .success = destino {
                #expect(texto.count <= EnlaceBrida.longitudMaxima)
                #expect(!texto.contains("#"))
            }
        }
    }
}
