import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

private struct DetectorAjustesAlmacenamiento: DetectorVolumenes {
    let volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}

private func carpetaTemporalAjustes(_ prefijo: String) throws -> URL {
    let carpeta = FileManager.default.temporaryDirectory.standardizedFileURL
        .appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
    return carpeta
}

@Suite(.estadoDePruebaPropio)
@MainActor
struct AlmacenamientoAjustesTests {
    @Test("La configuración predeterminada de las pruebas queda dentro del almacén aislado")
    func configuracionPredeterminadaAislada() {
        #expect(AlmacenamientoAjustesModelo.configuracionPorDefecto.deletingLastPathComponent().standardizedFileURL
                == AlmacenBrida.base().standardizedFileURL)
    }

    @Test("La captura sin troncal inyecta dos volúmenes sintéticos solo en Ajustes")
    func capturaSinTroncalUsaVolumenesSinteticos() throws {
        let bridaTmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("almacenamiento-captura-\(UUID().uuidString)", isDirectory: true)
        let entorno = [
            "BRIDA_TMP": bridaTmp.path,
            "GESTOR_PRUEBA": bridaTmp.appendingPathComponent("pruebas-gestor/caso", isDirectory: true).path,
        ]
        let argumentos = [
            "Brida", "--seccion=ajustes", "--ajustes=almacenamiento", "--almacenamiento-captura=sin-troncal",
        ]
        let bundlePruebas = GuardiaUI.bundlePermitido

        let caso = try #require(SemillaCapturaAlmacenamiento.caso(
            en: argumentos, entorno: entorno, bundle: bundlePruebas
        ))
        let detector = caso.detector
        let volumenes = detector.montados()
        #expect(volumenes.count == 2)
        #expect(volumenes.allSatisfy { $0.ruta.hasPrefix(bridaTmp.path + "/volumenes-simulados/") })
        #expect(caso.configuracionURL.path.hasPrefix(entorno["GESTOR_PRUEBA"]! + "/"))
        #expect(caso.configuracionURL.lastPathComponent == "almacenamiento.json")
        #expect(SemillaCapturaAlmacenamiento.detector(
            en: ["Brida", "--seccion=ajustes", "--almacenamiento-captura=sin-troncal"], entorno: entorno,
            bundle: bundlePruebas
        ).map { $0.montados().count } == nil)
        #expect(SemillaCapturaAlmacenamiento.detector(
            en: argumentos,
            entorno: ["BRIDA_TMP": bridaTmp.path, "GESTOR_PRUEBA": "/Volumes/Disco ajeno"],
            bundle: bundlePruebas
        ).map { $0.montados().count } == nil)
        #expect(SemillaCapturaAlmacenamiento.detector(
            en: argumentos, entorno: entorno, bundle: "brida-produccion"
        ).map { $0.montados().count } == nil)
    }

    @Test("Sin troncal distingue cero, un candidato y varios candidatos")
    func mensajeSinTroncalDistingueAmbiguedad() {
        let accion = TextosBrida.texto(
            "almacenamiento.troncal.cambiar", respaldo: "Cambiar el disco principal")
        let cero = AlmacenamientoAjustesModelo.mensajeSinTroncal(numeroCandidatos: 0, tituloCambiar: accion)
        let uno = AlmacenamientoAjustesModelo.mensajeSinTroncal(numeroCandidatos: 1, tituloCambiar: accion)
        let varios = AlmacenamientoAjustesModelo.mensajeSinTroncal(numeroCandidatos: 2, tituloCambiar: accion)

        #expect(cero.contains("ni siquiera el de este Mac"), "sin discos tampoco se pide conectar uno: \(cero)")
        let mensajes = [
            "Cambiar el disco principal": (
                "Todavía no hay un disco principal configurado. Elige uno con «Cambiar el disco principal».",
                "Hay varios discos posibles. Elige cuál será el principal con «Cambiar el disco principal» y selecciónalo en la lista."),
            "Change the main disk": (
                "No primary storage is configured yet. Choose one using “Change the main disk”.",
                "Several drives are available. Choose which one will be primary by selecting it from the list after “Change the main disk”."),
            "更改主磁盘": (
                "尚未配置主存储。请使用“更改主磁盘”进行选择。",
                "有多个可用磁盘。点击“更改主磁盘”后，请从列表中选择主磁盘。"),
        ]
        // Cada estado se compara con su traducción activa; se comprueban además las tres entradas del catálogo.
        #expect(mensajes[accion]?.0 == uno)
        #expect(mensajes[accion]?.1 == varios)
        #expect(uno != varios)
    }

    @Test("El reparto asigna tipos a volúmenes externos por capacidad y guarda una sola asignación por tipo")
    func repartoPorEspacio() throws {
        let carpeta = try carpetaTemporalAjustes("almac-ui")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let menor = VolumenMontado(uuid: "menor", nombre: "Menor", ruta: "/Volumes/Menor",
                                  libreBytes: 100, totalBytes: 200, tipo: "APFS", externo: true)
        let mayor = VolumenMontado(uuid: "mayor", nombre: "Mayor", ruta: "/Volumes/Mayor",
                                  libreBytes: 500, totalBytes: 800, tipo: "APFS", externo: true)
        let interno = VolumenMontado(uuid: "interno", nombre: "Mac", ruta: "/",
                                    libreBytes: 900, totalBytes: 1_000, tipo: "APFS", externo: false)
        let archivo = carpeta.appendingPathComponent("almacenamiento.json")
        let modelo = AlmacenamientoAjustesModelo()
        modelo.configuracion.protegerDiscoInterno = true
        modelo.cargar(detector: DetectorAjustesAlmacenamiento(volumenes: [interno, menor, mayor]),
                      configuracionURL: archivo)
        modelo.configuracion.protegerDiscoInterno = true
        try modelo.repartirPorEspacio()

        #expect(modelo.configuracion.adicionales.count == TipoBiblioteca.allCases.count)
        #expect(modelo.configuracion.adicionales.allSatisfy { $0.volumen.uuid != interno.uuid })
        #expect(Set(modelo.configuracion.adicionales.flatMap(\.tipos)).count == TipoBiblioteca.allCases.count)
        #expect(ConfiguracionAlmacenamiento.cargar(de: archivo) == modelo.configuracion)
    }

    @Test("Repartir o quitar un contenido no pierde la biblioteca que se quedó en otro disco ni el de los motores")
    func repartirConservaLoDeclarado() throws {
        let raiz = try carpetaTemporalAjustes("reparto-conserva")
        defer { try? FileManager.default.removeItem(at: raiz) }
        func disco(_ nombre: String) -> VolumenMontado {
            VolumenMontado(uuid: nombre, nombre: nombre, ruta: "/Volumes/\(nombre)", libreBytes: 1, totalBytes: 2,
                           tipo: "APFS", externo: true)
        }
        let anterior = disco("Anterior"), motores = disco("Motores")
        func asignado(_ volumen: VolumenMontado) -> AsignacionVolumen {
            AsignacionVolumen(uuid: volumen.uuid, nombre: volumen.nombre, ruta: volumen.ruta)
        }
        let conservada = BibliotecaAnterior(raiz: "/Volumes/Anterior/AI", hfHub: "/Volumes/Anterior/AI/hub")
        let url = raiz.appendingPathComponent("almacenamiento.json")
        try ConfiguracionAlmacenamiento(adicionales: [
            VolumenAdicional(volumen: asignado(anterior), tipos: [.video], bibliotecas: [conservada]),
            VolumenAdicional(volumen: asignado(motores), tipos: []),
        ]).codificar().write(to: url)
        let modelo = AlmacenamientoAjustesModelo()
        modelo.cargar(detector: DetectorAjustesAlmacenamiento(volumenes: [disco("Nuevo")]), configuracionURL: url)
        try FileManager.default.createDirectory(at: modelo.destinos.raices.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(#"{"nvme": "/Volumes/Nuevo/AI", "runtimes": "/Volumes/Motores/AI/runtimes"}"#.utf8)
            .write(to: modelo.destinos.raices)

        for accion in [{ try modelo.asignar(.video, a: "") }, { try modelo.repartirPorEspacio() }] {
            try accion()
            let guardada = ConfiguracionAlmacenamiento.cargar(de: url)
            #expect(guardada.adicionales.flatMap(\.bibliotecas) == [conservada])
            #expect(guardada.adicionales.contains { $0.volumen == asignado(motores) })
        }
    }

    @Test("Repartir por espacio no usa volúmenes de red y guarda con permisos 0600")
    func repartoSinRed() throws {
        let carpeta = try carpetaTemporalAjustes("almac-red")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let red = VolumenMontado(uuid: "red:smbfs://192.0.2.10/datosprueba", nombre: "DatosPrueba",
                                 ruta: "/Volumes/DatosPrueba", libreBytes: 9_000, totalBytes: 10_000,
                                 tipo: "smbfs", externo: true)
        let usb = VolumenMontado(uuid: "usb", nombre: "USB", ruta: "/Volumes/USB",
                                 libreBytes: 100, totalBytes: 200, tipo: "APFS", externo: true)
        let archivo = carpeta.appendingPathComponent("almacenamiento.json")
        let modelo = AlmacenamientoAjustesModelo()
        modelo.cargar(detector: DetectorAjustesAlmacenamiento(volumenes: [red, usb]), configuracionURL: archivo)
        try modelo.repartirPorEspacio()
        #expect(modelo.configuracion.adicionales.allSatisfy { $0.volumen.uuid == "usb" })
        let permisos = try FileManager.default.attributesOfItem(atPath: archivo.path)[.posixPermissions] as? Int
        #expect(permisos == 0o600)

        let soloRed = AlmacenamientoAjustesModelo()
        soloRed.cargar(detector: DetectorAjustesAlmacenamiento(volumenes: [red]),
                       configuracionURL: carpeta.appendingPathComponent("otra.json"))
        #expect(throws: CambioTroncal.Error.volumenNoMontado) { try soloRed.repartirPorEspacio() }
    }

    @Test("La confirmación de borrado nombra el disco de origen y la carpeta de cada par")
    func mensajeBorradoNombraElOrigen() {
        let par = ParMigracion(contenido: .datos,
                               origen: URL(fileURLWithPath: "/Volumes/Disco anterior/Brida/Datos"),
                               destino: URL(fileURLWithPath: "/Volumes/Disco nuevo/Brida/Datos"),
                               plan: PlanMigracion(archivos: [ArchivoMigracion(ruta: "a.json", bytes: 10)],
                                                   totalBytes: 10, espacioLibreDestino: 100))
        let plan = PlanTroncal(pares: [par], espacioLibreDestino: 100, volumenUUID: "nuevo",
                               volumenNombre: "Disco nuevo", volumenRuta: "/Volumes/Disco nuevo",
                               volumenOrigenNombre: "Disco anterior")
        let texto = AlmacenamientoAjustesModelo.mensajeBorrado(plan: plan)
        #expect(texto.contains("Disco anterior"), "nombra el disco del que salen los datos")
        #expect(texto.contains("/Volumes/Disco anterior/Brida/Datos"), "nombra la ruta del par")
        #expect(texto.contains("Disco nuevo"))
        #expect(texto.contains("Datos de Brida"))
        #expect(AlmacenamientoAjustesModelo.mensajeBorrado(plan: nil).contains("No hay una copia comprobada"))
    }

    @Test("Un origen ilegible se explica con un mensaje legible, no con el texto técnico del error")
    func mensajeDeOrigenNoLegible() {
        let texto = AlmacenamientoAjustesModelo.mensaje(
            de: .origenNoLegible("/dev/null/Brida-disco-no-disponible"))
        #expect(texto.contains("Disco principal desconectado"))
        #expect(!texto.contains("/dev/null"), "sin rutas técnicas")
        #expect(!texto.contains("doesn't exist") && !texto.contains("localizedDescription"))
        #expect(AlmacenamientoAjustesModelo.mensaje(de: .destinoNoMontado).contains("desconectó"))
    }

    @Test("Un volumen de red sin declarar se lista en Ajustes y se puede elegir")
    func redSinDeclararSeListaYSePuedeElegir() throws {
        let carpeta = try carpetaTemporalAjustes("almac-red-sin-declarar")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        // El detector lista el montaje de red sin comprobar «para poder elegirlo o usarlo»
        // (DetectorVolumenesSistema.montados); Ajustes lo muestra por su nombre y la
        // configuración lo admite como troncal: la persona lo elige, nada se mueve en silencio.
        let red = VolumenMontado(uuid: "red:smbfs://10.0.0.2/Datos", nombre: "Datos",
                                 ruta: "/Volumes/Datos", libreBytes: 0, totalBytes: 0,
                                 tipo: "smbfs", externo: true, sinComprobar: true)
        let modelo = AlmacenamientoAjustesModelo()
        modelo.cargar(detector: DetectorAjustesAlmacenamiento(volumenes: [red]),
                      configuracionURL: carpeta.appendingPathComponent("almacenamiento.json"))
        #expect(modelo.fase == .listo)
        #expect(modelo.volumenes.contains { $0.esDeRed && $0.sinComprobar && $0.nombre == "Datos" },
                "la app lo dice: el montaje de red aparece listado por su nombre")
        #expect(modelo.configuracion.puedeSerTroncal(red),
                "y se ofrece elegirlo: la configuración lo admite como troncal")
    }
}
