//
//  BloquePuertosSwiftTests.swift — el candado entre procesos de un bloque de puertos
//
//  Dos procesos no pueden tener el mismo bloque a la vez, y el cerrojo se libera si el proceso que lo tiene
//  muere (el SO lo suelta). El hijo es un proceso Python real que toma el mismo cerrojo con fcntl.flock
//  sobre la misma ruta global que usa `puertos_prueba` del paquete; el padre usa `BloquePuertosSwift`, el
//  helper Swift de las suites de vía real. La base 30000 está alejada de las suites reales (8890 y 9390) y
//  ninguno de los dos procesos la selecciona antes de la prueba. Estas pruebas del mecanismo usan siempre
//  una carpeta de candados propia dentro de `BRIDA_TMP`, creada por la función de producción: ninguna
//  escribe en la compartida de la máquina.
//

import Darwin
import Foundation
import GestorModelosCore
import Testing

@Suite("Candado de bloque de puertos entre procesos", .estadoDePruebaPropio)
nonisolated struct BloquePuertosSwiftTests {
    // Base propia y alejada de las suites (8890/9390): no la usa ninguna suite de vía real.
    private static let basePrueba = 30_000

    private func mensajeDeReservaInvalida(base: Int, carpeta: String) async -> String? {
        do {
            let bloque = try await BloquePuertosSwift.reservar(base: base, esperaSegundos: 0,
                                                               carpeta: carpeta)
            bloque.liberar()
            return nil
        } catch let error as ErrorConfiguracionPuertosSwift {
            return error.mensaje
        } catch let error as ErrorBloquePuertosSwift {
            return error.mensaje
        } catch {
            return nil
        }
    }

    private func mensajeDeReservaLibreInvalida(base: Int, candidatos: Int, carpeta: String) async -> String? {
        do {
            let bloque = try await BloquePuertosSwift.reservarLibre(desde: base, candidatos: candidatos,
                                                                    carpeta: carpeta)
            bloque.liberar()
            return nil
        } catch let error as ErrorConfiguracionPuertosSwift {
            return error.mensaje
        } catch let error as ErrorBloquePuertosSwift {
            return error.mensaje
        } catch {
            return nil
        }
    }

    private func mensajeDeConfiguracionInvalida(base: Int, bloques: Int) -> String? {
        do {
            try BloquePuertosSwift.validarConfiguracionPuertos(base: base, bloques: bloques)
            return nil
        } catch let error as ErrorConfiguracionPuertosSwift {
            return error.mensaje
        } catch let error as ErrorBloquePuertosSwift {
            return error.mensaje
        } catch {
            return nil
        }
    }

    private static func interpretePython() -> String? {
        for candidato in ["/usr/bin/python3", "/opt/homebrew/bin/python3.12"] {
            if FileManager.default.fileExists(atPath: candidato) { return candidato }
        }
        return nil
    }

    private static func vectorC(_ valores: [String]) throws -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
        let vector = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: valores.count + 1)
        for (indice, valor) in valores.enumerated() {
            guard let cadena = strdup(valor) else {
                for anterior in 0..<indice {
                    if let cadenaAnterior = vector[anterior] { free(cadenaAnterior) }
                }
                vector.deallocate()
                throw ErrorBloquePuertosSwift(mensaje: "no se pudieron preparar los argumentos del proceso Python")
            }
            vector[indice] = cadena
        }
        vector[valores.count] = nil
        return vector
    }

    private static func liberarVectorC(_ vector: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) {
        var indice = 0
        while let cadena = vector[indice] {
            free(cadena)
            indice += 1
        }
        vector.deallocate()
    }

    /// Espera a que aparezca el marcador sin bloquear el hilo cooperativo.
    private static func esperarArchivo(path: String, plazo: TimeInterval) async throws -> Bool {
        let limite = Date().addingTimeInterval(plazo)
        while Date() < limite {
            if FileManager.default.fileExists(atPath: path) { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test("La carpeta de candados es BRIDA_PUERTO_LOCK_DIR si es local, y si no la compartida de la máquina")
    func precedenciaDeCarpeta() {
        let indicada = BloquePuertosSwift.resolverCarpetaCandados(
            entorno: ["BRIDA_PUERTO_LOCK_DIR": "/private/tmp/lock-b", "BRIDA_TMP": "/private/tmp/tmp-a"],
            sonda: { _ in true })
        #expect(indicada.error == nil)
        #expect(indicada.ruta == "/private/tmp/lock-b")

        let compartida = BloquePuertosSwift.resolverCarpetaCandados(entorno: [:], sonda: { _ in true })
        #expect(compartida.error == nil)
        #expect(compartida.ruta == "/private/tmp/brida-puertos")

        // La compartida no cuelga del `tmp/` de ningún checkout: borradores y vivo se excluyen entre sí.
        let enCheckout = BloquePuertosSwift.resolverCarpetaCandados(
            entorno: ["BRIDA_TMP": BloquePuertosSwift.raizTemporalCheckout], sonda: { _ in true })
        #expect(enCheckout.ruta == "/private/tmp/brida-puertos")
    }

    @Test("La reserva acepta el primer bloque alineado desde 1024 y rechaza el anterior")
    func limitesInferioresDeConfiguracion() async throws {
        let carpetaValida = try carpetaDePrueba("test-limite-inferior-valido")
        defer { try? FileManager.default.removeItem(atPath: carpetaValida) }
        try BloquePuertosSwift.validarConfiguracionPuertos(base: 1030, bloques: 1)
        #expect(mensajeDeConfiguracionInvalida(base: 1030, bloques: 0)
                == "el número de bloques debe ser al menos 1: 0")
        #expect(mensajeDeConfiguracionInvalida(base: 1030, bloques: Int.max)
                == "configuración de puertos: el puerto \(Int.max) está fuera del rango legal 1024–65535")

        let carpetaMinimaNoAlineada = carpetaValida + "/base-1024"
        #expect(mensajeDeConfiguracionInvalida(base: 1024, bloques: 1)
                == "configuración de puertos: la base 1024 debe ser múltiplo de 10 para no solapar bloques")
        #expect(await mensajeDeReservaInvalida(base: 1024, carpeta: carpetaMinimaNoAlineada)
                == "configuración de puertos: la base 1024 debe ser múltiplo de 10 para no solapar bloques")
        #expect(!FileManager.default.fileExists(atPath: carpetaMinimaNoAlineada),
                "la base mínima no alineada creó la carpeta de candados")

        let carpetaInvalida = carpetaValida + "/fuera-de-rango"
        #expect(await mensajeDeReservaInvalida(base: 1020, carpeta: carpetaInvalida)
                == "configuración de puertos: el puerto 1020 está fuera del rango legal 1024–65535")
        #expect(!FileManager.default.fileExists(atPath: carpetaInvalida),
                "la configuración inválida creó la carpeta de candados")
        #expect(!BloquePuertosSwift.puertoEnRango(1023))
        #expect(BloquePuertosSwift.puertoEnRango(1024))
    }

    @Test("La validación acepta el bloque superior completo y rechaza el siguiente")
    func limitesSuperioresDeConfiguracion() async throws {
        let carpetaValida = try carpetaDePrueba("test-limite-superior-valido")
        defer { try? FileManager.default.removeItem(atPath: carpetaValida) }
        try BloquePuertosSwift.validarConfiguracionPuertos(base: 65520, bloques: 1)

        let carpetaInvalida = carpetaValida + "/fuera-de-rango"
        #expect(mensajeDeConfiguracionInvalida(base: 65530, bloques: 1)
                == "configuración de puertos: el puerto 65539 está fuera del rango legal 1024–65535")
        #expect(await mensajeDeReservaInvalida(base: 65530, carpeta: carpetaInvalida)
                == "configuración de puertos: el puerto 65539 está fuera del rango legal 1024–65535")
        #expect(!FileManager.default.fileExists(atPath: carpetaInvalida),
                "la configuración inválida creó la carpeta de candados")
        #expect(BloquePuertosSwift.puertoEnRango(65535))
        #expect(!BloquePuertosSwift.puertoEnRango(65536))
    }

    @Test("La configuración valida el extremo de varios bloques antes de sondear")
    func limiteSuperiorDeVariosBloques() async throws {
        try BloquePuertosSwift.validarConfiguracionPuertos(base: 65510, bloques: 2)
        let carpeta = try carpetaDePrueba("test-limite-superior-multiples")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        let carpetaInvalida = carpeta + "/fuera-de-rango"
        #expect(mensajeDeConfiguracionInvalida(base: 65520, bloques: 2)
                == "configuración de puertos: el puerto 65539 está fuera del rango legal 1024–65535")
        #expect(await mensajeDeReservaLibreInvalida(base: 65520, candidatos: 2, carpeta: carpetaInvalida)
                == "configuración de puertos: el puerto 65539 está fuera del rango legal 1024–65535")
        #expect(!FileManager.default.fileExists(atPath: carpetaInvalida),
                "la configuración inválida creó la carpeta antes de validar todos los bloques")
    }

    @Test("Una carpeta en un volumen de red se rechaza y la reserva no crea el cerrojo")
    func volumenDeRedSeRechaza() async {
        let resolucion = BloquePuertosSwift.resolverCarpetaCandados(
            entorno: ["BRIDA_PUERTO_LOCK_DIR": "/Volumes/__volumen_sintetico__/tmp/candados"],
            sonda: { _ in false })
        #expect(resolucion.error?.contains("volumen de red") == true)
        #expect(resolucion.ruta == "/Volumes/__volumen_sintetico__/tmp/candados")
    }

    @Test("Un statfs que no responde no se confunde con un volumen de red")
    func statfsIndeterminado() {
        let resolucion = BloquePuertosSwift.resolverCarpetaCandados(
            entorno: ["BRIDA_PUERTO_LOCK_DIR": "/private/tmp/inexistente-red01"],
            sonda: { _ in nil })
        #expect(resolucion.error?.contains("volumen de red") == false)
        #expect(resolucion.error?.contains("statfs") == true)
    }

    @Test("esVolumenLocal distingue el disco local de un volumen de red")
    func volumenLocalContraRutasReales() {
        #expect(esVolumenLocal("/"))
        #expect(esVolumenLocal(NSTemporaryDirectory()))
        let smb = "/Volumes/__volumen_sintetico__/DATOS_ANTIGUOS/Brida/tmp"
        let sondaRed: @Sendable (String) -> Bool? = { $0.hasPrefix("/Volumes/__volumen_sintetico__") ? false : true }
        #expect(!esVolumenLocal(smb, sonda: sondaRed))
    }

    @Test("La raíz de sandboxes es BRIDA_TMP; sin ella, el tmp local del checkout")
    func precedenciaDeRaizTemporal() {
        let conTemporal = BloquePuertosSwift.resolverRaizTemporalPruebas(
            entorno: ["BRIDA_TMP": "/tmp/tmp-a"], sonda: { _ in true })
        #expect(conTemporal.error == nil)
        #expect(conTemporal.ruta == "/tmp/tmp-a")

        let sinTemporal = BloquePuertosSwift.resolverRaizTemporalPruebas(entorno: [:], sonda: { _ in true })
        #expect(sinTemporal.ruta == BloquePuertosSwift.raizTemporalCheckout)

        let checkoutEnRed = BloquePuertosSwift.resolverRaizTemporalPruebas(
            entorno: [:], sonda: { _ in false })
        #expect(checkoutEnRed.ruta == "/private/tmp/brida-pruebas")
    }

    @Test("La carpeta compartida no sigue enlaces y se crea con modo 0700")
    func carpetaCompartidaEndurecida() throws {
        let carpeta = try carpetaDePrueba("test-candados")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }

        let destino = carpeta + "/real"
        let enlace = carpeta + "/enlace"
        try FileManager.default.createDirectory(atPath: destino, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: enlace, withDestinationPath: destino)
        #expect(BloquePuertosSwift.prepararCarpetaCompartida(enlace)?.contains("no es un directorio") == true)

        let nueva = carpeta + "/nueva"
        #expect(BloquePuertosSwift.prepararCarpetaCompartida(nueva) == nil)
        let atributos = try FileManager.default.attributesOfItem(atPath: nueva)
        #expect((atributos[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test("Un override de candado con enlace simbólico se rechaza sin canonicalizarlo")
    func overrideConEnlaceSeRechaza() throws {
        let carpeta = try carpetaDePrueba("test-enlace")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }

        let destino = carpeta + "/real"
        let enlace = carpeta + "/enlace"
        try FileManager.default.createDirectory(atPath: destino, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: enlace, withDestinationPath: destino)

        // El enlace es la propia carpeta configurada: se rechaza, no se acepta su destino canónico.
        let directa = BloquePuertosSwift.resolverCarpetaCandados(
            entorno: ["BRIDA_PUERTO_LOCK_DIR": enlace], sonda: { _ in true })
        #expect(directa.error?.contains("enlace simbólico") == true, "error: \(directa.error ?? "ninguno")")
        #expect(directa.ruta == enlace, "el resolvedor no debe cambiar la ruta configurada")

        // Un componente intermedio también se rechaza, aunque la carpeta final no exista todavía.
        let interior = enlace + "/candados"
        let intermedia = BloquePuertosSwift.resolverCarpetaCandados(
            entorno: ["BRIDA_PUERTO_LOCK_DIR": interior], sonda: { _ in true })
        #expect(intermedia.error?.contains("enlace simbólico") == true, "error: \(intermedia.error ?? "ninguno")")
    }

    @Test("Una carpeta existente con permisos distintos de 0700 se rechaza y no se corrige en silencio")
    func carpetaExistenteAbiertaSeRechaza() throws {
        let carpeta = try carpetaDePrueba("test-permisos")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: carpeta)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: carpeta)
            try? FileManager.default.removeItem(atPath: carpeta)
        }

        #expect(BloquePuertosSwift.prepararCarpetaCompartida(carpeta)?.contains("0700") == true)
        let antes = try FileManager.default.attributesOfItem(atPath: carpeta)[.posixPermissions] as? NSNumber
        #expect(antes?.intValue == 0o755, "la carpeta se corrigió en silencio: \(antes?.intValue ?? -1)")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: carpeta)
        #expect(BloquePuertosSwift.prepararCarpetaCompartida(carpeta) == nil)
    }

    @Test("Una carpeta con un UID esperado ajeno se rechaza sin tocarla")
    func propietarioAjenoSeRechaza() throws {
        let carpeta = try carpetaDePrueba("test-uid")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: carpeta)
        defer { try? FileManager.default.removeItem(atPath: carpeta) }

        // La carpeta es del usuario actual, pero la comprobación recibe otro UID: simula un dueño ajeno
        // sin necesitar privilegios. Si la comprobación de propietario desapareciera, no habría error.
        let error = BloquePuertosSwift.prepararCarpetaCompartida(carpeta, uidEsperado: getuid() &+ 1)
        #expect(error?.contains("otro usuario") == true, "error: \(error ?? "ninguno")")
        let atributos = try FileManager.default.attributesOfItem(atPath: carpeta)
        #expect((atributos[.posixPermissions] as? NSNumber)?.intValue == 0o700,
                "la carpeta se tocó al rechazarla")
        #expect(BloquePuertosSwift.prepararCarpetaCompartida(carpeta) == nil)
    }

    /// Modo POSIX de `ruta` sin seguir enlaces, o `nil` si no existe.
    private static func modo(_ ruta: String) -> mode_t? {
        var info = stat()
        return lstat(ruta, &info) == 0 ? info.st_mode & 0o7777 : nil
    }

    @Test("La carpeta nace en 0700 con cualquier umask, también si quita permisos al dueño",
          arguments: [0o022, 0o277, 0o777] as [mode_t])
    func carpetaIndependienteDelUmask(mascara: mode_t) async throws {
        let carpeta = try carpetaDePrueba("test-umask")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        let candados = carpeta + "/candados"

        // El umask es de todo el proceso: se cambia en uno aparte para no afectar a las pruebas en paralelo.
        await #expect(processExitsWith: .success) { [candados = candados as String, mascara = mascara as mode_t] in
            umask(mascara)
            exit(BloquePuertosSwift.prepararCarpetaCompartida(candados) == nil ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        #expect(Self.modo(candados) == 0o700)
    }

    @Test("La ruta no existe hasta que la carpeta ya es 0700 y no quedan restos")
    func carpetaSePublicaDeUnaVez() throws {
        let carpeta = try carpetaDePrueba("test-publicacion")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        let candados = carpeta + "/candados"

        var antes: [String: mode_t?] = [:]
        // La barra final es una forma válida de BRIDA_PUERTO_LOCK_DIR y no puede cambiar dónde se publica.
        let error = BloquePuertosSwift.prepararCarpetaCompartida(candados + "/", antesDeCrear: {
            for nombre in (try? FileManager.default.contentsOfDirectory(atPath: carpeta)) ?? [] {
                antes[nombre] = Self.modo(carpeta + "/" + nombre)
            }
        })

        #expect(error == nil, "error: \(error ?? "ninguno")")
        #expect(antes.count == 1 && antes.keys.first?.hasPrefix("candados.nueva-") == true, "había: \(antes)")
        #expect(antes.values.first == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: carpeta) == ["candados"])
    }

    @Test("Varias reservas a la vez desde una carpeta inexistente la comparten sin rechazarla")
    func reservasSimultaneasDesdeCero() async throws {
        let carpeta = try carpetaDePrueba("test-desde-cero")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        for ronda in 0..<10 {
            let candados = carpeta + "/candados-\(ronda)"
            try await withThrowingTaskGroup(of: Void.self) { grupo in
                for indice in 0..<8 {
                    grupo.addTask {
                        let bloque = try await BloquePuertosSwift.reservar(
                            base: Self.basePrueba + 100 + indice * BloquePuertosSwift.tamanoBloque,
                            esperaSegundos: 2, carpeta: candados)
                        bloque.liberar()
                    }
                }
                try await grupo.waitForAll()
            }
            #expect(Self.modo(candados) == 0o700)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: carpeta).allSatisfy { !$0.contains(".nueva-") })
    }

    @Test("Dos procesos no pueden tener el mismo bloque a la vez, y el cerrojo se libera si el proceso muere")
    func dosProcesosUnaBaseYMuerte() async throws {
        let carpeta = try carpetaDePrueba("test-bloque-puertos")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        let listo = carpeta + "/listo"
        // El hijo abre el cerrojo antes que el padre: la carpeta la prepara la función de producción.
        let candados = carpeta + "/candados"
        try #require(BloquePuertosSwift.prepararCarpetaCompartida(candados) == nil)
        let rutaCerrojo = candados + "/bloque-\(Self.basePrueba).lock"

        let python = try #require(Self.interpretePython(), "sin python3: no se puede lanzar el hijo")

        // El hijo toma el cerrojo con fcntl.flock sobre el mismo archivo (misma mecánica y nombre que
        // puertos_prueba del backend), anuncia su toma y se queda esperando al kill.
        let guión = """
        import fcntl, os, sys, time
        archivo, listo, base = sys.argv[1], sys.argv[2], int(sys.argv[3])
        fd = os.open(archivo, os.O_RDWR | os.O_CREAT, 0o644)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            with open(listo + ".ocupado", "w") as f:
                f.write("1")
            sys.exit(1)
        with open(listo, "w") as f:
            f.write("1")
        time.sleep(60)
        """

        let argumentos = try Self.vectorC([python, "-c", guión, rutaCerrojo, listo, String(Self.basePrueba)])
        let casa = carpeta + "/home"
        try FileManager.default.createDirectory(atPath: casa, withIntermediateDirectories: true)
        let entorno = try Self.vectorC([
            "HOME=\(casa)",
            "PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR=\(carpeta)",
            "PYTHONDONTWRITEBYTECODE=1",
        ])
        defer {
            Self.liberarVectorC(argumentos)
            Self.liberarVectorC(entorno)
        }
        var pid: pid_t = 0
        let errorInicio = python.withCString {
            posix_spawn(&pid, $0, nil, nil, UnsafePointer(argumentos), UnsafePointer(entorno))
        }
        guard errorInicio == 0 else {
            throw ErrorBloquePuertosSwift(mensaje: "no se pudo iniciar el proceso Python (errno \(errorInicio))")
        }
        var recogido = false
        var estadoEspera: Int32 = 0
        defer {
            if !recogido {
                _ = kill(pid, SIGKILL)
                _ = waitpid(pid, &estadoEspera, 0)
            }
        }

        // Si el hijo reportó que el bloque ya estaba ocupado, la prueba no puede validar nada.
        if try await !Self.esperarArchivo(path: listo, plazo: 15) {
            if FileManager.default.fileExists(atPath: listo + ".ocupado") {
                Issue.record("el bloque \(Self.basePrueba)-\(Self.basePrueba + 9) estaba ocupado antes de la prueba")
            } else {
                Issue.record("el hijo no alcanzó a tomar el cerrojo del bloque \(Self.basePrueba)-\(Self.basePrueba + 9) en 15 s")
            }
            return
        }

        // 1. El padre (vía BloquePuertosSwift) no puede tomar el mismo bloque: el hijo lo tiene.
        var errorPadre: Error?
        do {
            let bloqueFantasma = try await BloquePuertosSwift.reservar(base: Self.basePrueba, esperaSegundos: 1.5,
                                                                   carpeta: candados)
            bloqueFantasma.liberar()
        } catch {
            errorPadre = error
        }
        let mensajePadre = errorPadre.map { String(describing: $0) } ?? "ningún error"
        #expect(errorPadre != nil, "el padre tomó el bloque que el hijo tiene tomado")
        #expect(mensajePadre.contains("ocupado"), "mensaje claro: \(mensajePadre)")
        #expect(mensajePadre.contains("\(Self.basePrueba)-\(Self.basePrueba + 9)"), "mensaje no nombra el bloque: \(mensajePadre)")

        // El hijo muere (SIGKILL: ni siquiera una señal lo alcanza).
        _ = kill(pid, SIGKILL)
        let pidMuerto = waitpid(pid, &estadoEspera, 0)
        recogido = true
        #expect(pidMuerto == pid)

        // 2. El hijo murió: el SO liberó el cerrojo y el padre puede tomar el bloque.
        let bloque = try await BloquePuertosSwift.reservar(base: Self.basePrueba, esperaSegundos: 10,
                                                           carpeta: candados)
        #expect(bloque.archivo == rutaCerrojo, "cerrojo incorrecto: \(bloque.archivo)")

        // 3. Dentro del mismo proceso no se puede tomar dos veces el mismo bloque: otra llamada con el
        //    cerrojo ya tomado debe fallar con el mensaje claro (flock es por descripción de archivo).
        var errorSegundo: Error?
        do {
            let segundo = try await BloquePuertosSwift.reservar(base: Self.basePrueba, esperaSegundos: 0.75, carpeta: candados)
            segundo.liberar()
        } catch {
            errorSegundo = error
        }
        let mensajeSegundo = errorSegundo.map { String(describing: $0) } ?? "ningún error"
        #expect(errorSegundo != nil, "el proceso tomó dos veces el mismo bloque")
        #expect(mensajeSegundo.contains("ocupado"), "mensaje claro: \(mensajeSegundo)")

        // 4. Al liberar, el cerrojo vuelve a quedar disponible.
        bloque.liberar()
        let bloqueNuevo = try await BloquePuertosSwift.reservar(base: Self.basePrueba, esperaSegundos: 5,
                                                                carpeta: candados)
        bloqueNuevo.liberar()
    }

    @Test("Una base desalineada se rechaza antes de crear un cerrojo")
    func rechazaBaseDesalineada() async throws {
        let carpeta = try carpetaDePrueba("test-desalineada")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        var mensaje: String?
        do {
            _ = try await BloquePuertosSwift.reservar(base: Self.basePrueba + 1, esperaSegundos: 0,
                                                      carpeta: carpeta + "/candados")
        } catch {
            mensaje = String(describing: error)
        }
        #expect(mensaje?.contains("múltiplo de 10") == true)
        #expect(!FileManager.default.fileExists(atPath: carpeta + "/candados"), "se creó antes de validar la base")
    }

    @Test("La asignación de bloque salta uno cuyo cerrojo toma otra suite")
    func asignacionSaltaBloqueTomadoPorOtraSuite() async throws {
        // Simula a otra suite: un flock externo de este proceso toma el cerrojo de una base
        // candidata. Para flock, dos descriptores del mismo proceso se excluyen entre sí igual
        // que entre procesos. La asignación que empieza en esa base debe saltarla y devolver el
        // siguiente bloque libre; si tomara la base tomada, el arreglo estaría roto.
        let base = 60_000 + Int.random(in: 0..<150) * BloquePuertosSwift.tamanoBloque
        let carpeta = try carpetaDePrueba("test-asignacion")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        let candados = carpeta + "/candados"
        try #require(BloquePuertosSwift.prepararCarpetaCompartida(candados) == nil)
        let ruta = candados + "/bloque-\(base).lock"
        let descriptorExterno = open(ruta, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        #expect(descriptorExterno >= 0, "no se pudo abrir el cerrojo de prueba \(ruta)")
        #expect(flock(descriptorExterno, LOCK_EX | LOCK_NB) == 0,
                "no se pudo tomar el cerrojo de prueba del bloque \(base): otra prueba lo tiene")
        defer { close(descriptorExterno) }

        let bloque = try await BloquePuertosSwift.reservarLibre(desde: base, candidatos: 50, carpeta: candados)
        #expect(bloque.base != base, "la asignación tomó el bloque que la suite externa tiene tomado")
        bloque.liberar()
    }

    @Test("Detecta si el archivo del cerrojo se reemplazó después de abrirlo")
    func identidadDelArchivo() throws {
        let carpeta = try carpetaDePrueba("test-identidad")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        let ruta = carpeta + "/bloque.lock"
        let anterior = carpeta + "/bloque.anterior"
        #expect(FileManager.default.createFile(atPath: ruta, contents: Data()))
        let descriptor = open(ruta, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else {
            let causa = errno
            throw ErrorBloquePuertosSwift(mensaje: "no se pudo abrir el archivo de prueba (errno \(causa))")
        }
        defer { close(descriptor) }
        #expect(BloquePuertosSwift.identidadEnRutaCoincide(archivo: ruta, descriptor: descriptor))

        try FileManager.default.moveItem(atPath: ruta, toPath: anterior)
        #expect(FileManager.default.createFile(atPath: ruta, contents: Data()))
        #expect(!BloquePuertosSwift.identidadEnRutaCoincide(archivo: ruta, descriptor: descriptor))
    }

    @Test("Un fallo al abrir el cerrojo informa la causa, no una contención")
    func errorDeApertura() async throws {
        let carpeta = try carpetaDePrueba("test-apertura")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }
        let candados = carpeta + "/candados"
        try #require(BloquePuertosSwift.prepararCarpetaCompartida(candados) == nil)
        let base = Self.basePrueba + 40
        // Un directorio donde debe ir el archivo del cerrojo: `open` falla con EISDIR.
        try FileManager.default.createDirectory(atPath: candados + "/bloque-\(base).lock",
                                                withIntermediateDirectories: false)

        var mensaje: String?
        do {
            _ = try await BloquePuertosSwift.reservar(base: base, esperaSegundos: 0.2, carpeta: candados)
        } catch {
            mensaje = String(describing: error)
        }
        #expect(mensaje?.contains("no se pudo abrir") == true)
        #expect(mensaje?.contains("errno") == true)
        #expect(mensaje?.contains("ocupado por otro proceso") == false)
    }

    @Test("El proceso hijo no conserva el cerrojo después de ejecutar")
    func descriptorNoSeHeredaAlEjecutar() async throws {
        let carpeta = try carpetaDePrueba("test-cloexec")
        defer { try? FileManager.default.removeItem(atPath: carpeta) }

        let python = try #require(Self.interpretePython(), "sin python3: no se puede lanzar el hijo")
        let base = Self.basePrueba + 20
        let candados = carpeta + "/candados"
        let ruta = candados + "/bloque-\(base).lock"
        let listo = carpeta + "/listo"
        let seguir = carpeta + "/seguir"
        let resultado = carpeta + "/resultado"
        let bloque = try await BloquePuertosSwift.reservar(base: base, esperaSegundos: 2, carpeta: candados)

        let guión = """
        import fcntl, os, sys, time
        archivo, listo, seguir, resultado = sys.argv[1:]
        with open(listo, "w") as f:
            f.write("listo")
        while not os.path.exists(seguir):
            time.sleep(0.01)
        fd = os.open(archivo, os.O_RDWR | os.O_CREAT, 0o644)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            estado = "ocupado"
        else:
            estado = "libre"
        with open(resultado, "w") as f:
            f.write(estado)
        """
        let casa = carpeta + "/home"
        try FileManager.default.createDirectory(atPath: casa, withIntermediateDirectories: true)
        let argumentos = try Self.vectorC([python, "-c", guión, ruta, listo, seguir, resultado])
        let entorno = try Self.vectorC([
            "HOME=\(casa)",
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR=\(carpeta)",
            "PYTHONDONTWRITEBYTECODE=1",
        ])
        defer {
            Self.liberarVectorC(argumentos)
            Self.liberarVectorC(entorno)
        }
        var pid: pid_t = 0
        let errorInicio = python.withCString {
            posix_spawn(&pid, $0, nil, nil, UnsafePointer(argumentos), UnsafePointer(entorno))
        }
        guard errorInicio == 0 else {
            throw ErrorBloquePuertosSwift(mensaje: "no se pudo iniciar el proceso Python (errno \(errorInicio))")
        }
        var recogido = false
        var estadoEspera: Int32 = 0
        defer {
            if !recogido {
                _ = kill(pid, SIGKILL)
                _ = waitpid(pid, &estadoEspera, 0)
            }
        }
        guard try await Self.esperarArchivo(path: listo, plazo: 5) else {
            throw ErrorBloquePuertosSwift(mensaje: "el proceso Python no confirmó el arranque")
        }

        bloque.liberar()
        // No se puede escribir «seguir» hasta que el bloque quede REALMENTE libre: el padre toma
        // el cerrojo con un descriptor nuevo y lo suelta de inmediato. Si no puede tomarlo, el
        // hijo heredó el cerrojo (o la liberación no es visible) y la prueba falla aquí, en vez
        // de dejar que el hijo repita la carrera.
        let verificacion = open(ruta, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard verificacion >= 0 else {
            throw ErrorBloquePuertosSwift(mensaje: "no se pudo reabrir el cerrojo tras liberarlo (errno \(errno))")
        }
        // Cualquier otro proceso que esté naciendo a la vez tiene una copia unos milisegundos; el hijo de la prueba, si lo
        // hubiera heredado, no la soltaría hasta que se le diga «seguir». Por eso se insiste antes de acusarlo.
        var tomado = flock(verificacion, LOCK_EX | LOCK_NB) != 0
        var causa = errno
        for _ in 0..<100 where tomado {
            try await Task.sleep(for: .milliseconds(20))
            tomado = flock(verificacion, LOCK_EX | LOCK_NB) != 0
            causa = errno
        }
        if tomado {
            close(verificacion)
            throw ErrorBloquePuertosSwift(
                mensaje: "el bloque \(base)-\(base + BloquePuertosSwift.tamanoBloque - 1) quedó tomado tras liberarlo (errno \(causa)): el hijo heredó el cerrojo")
        }
        close(verificacion)
        try Data().write(to: URL(fileURLWithPath: seguir))
        guard try await Self.esperarArchivo(path: resultado, plazo: 5) else {
            throw ErrorBloquePuertosSwift(mensaje: "el proceso Python no informó el resultado del cerrojo")
        }
        let pidRecogido = waitpid(pid, &estadoEspera, 0)
        recogido = true
        #expect(pidRecogido == pid)
        #expect((estadoEspera >> 8) == 0, "el proceso Python terminó con estado \(estadoEspera)")
        let estado = try String(contentsOfFile: resultado, encoding: .utf8)
        #expect(estado == "libre", "el hijo heredó el cerrojo y mantuvo bloqueado el bloque")
    }
}
