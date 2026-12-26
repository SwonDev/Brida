//
//  AsistentePrimeraEjecucionTests.swift — los pasos de la puesta en marcha, qué se recuerda y cuándo se abre sola
//
//  No abren ventana ni consultan el backend.
//

import AVFoundation
import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Pasos de la puesta en marcha", .estadoDePruebaPropio)
@MainActor
struct AsistentePrimeraEjecucionTests {
    private func temporal() -> URL {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("puesta-en-marcha-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        return carpeta
    }

    private func almacen(_ carpeta: URL, permisos: PermisosFalsos = PermisosFalsos(),
                         paso: PasoAsistentePrimeraEjecucion? = nil) -> AlmacenAsistentePrimeraEjecucion {
        AlmacenAsistentePrimeraEjecucion(
            repositorio: RepositorioProgresoAsistente(directorio: carpeta), servicioPermisos: permisos, pasoInicial: paso)
    }

    @Test("La persona pasa por tres pasos y ninguno le pregunta por un motor")
    func pasos() {
        #expect(PasoAsistentePrimeraEjecucion.allCases == [.uso, .descarga, .permisos])
        #expect(PasoAsistentePrimeraEjecucion.allCases.map(\.numero) == [1, 2, 3])
        #expect(PasoAsistentePrimeraEjecucion.uso.anterior == nil && PasoAsistentePrimeraEjecucion.permisos.siguiente == nil)
        for paso in PasoAsistentePrimeraEjecucion.allCases {
            #expect(!"\(paso.titulo) \(paso.pregunta) \(paso.detalle)".localizedCaseInsensitiveContains("motor"))
        }
    }

    @Test("Cada capacidad del catálogo tiene un uso que la pide, y lo repetido se instala una vez")
    func usosYCapacidades() {
        #expect(Set(UsoBrida.allCases.flatMap(\.capacidades)) == Set(CapacidadBrida.allCases))
        #expect(CapacidadBrida.allCases.allSatisfy { $0.uso.capacidades.contains($0) })
        let progreso = ProgresoAsistentePrimeraEjecucion(usos: [.documentos, .conversar, .voz])
        #expect(progreso.capacidades == [.chat, .tts, .embeddings])
    }

    @Test("Recorrer los pasos, cerrar y reabrir conserva lo elegido y dónde se quedó")
    func recorridoYReanudacion() {
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let primera = almacen(carpeta)
        primera.continuar(planResuelto: false)
        #expect(primera.paso == .uso, "Sin elegir nada no se avanza")
        primera.alternarUso(.conversar)
        primera.alternarUso(.musica)
        primera.alternarUso(.musica)
        primera.continuar(planResuelto: false)
        #expect(primera.paso == .descarga)

        let segunda = almacen(carpeta)
        #expect(segunda.paso == .descarga && segunda.progreso.usos == [.conversar])
        segunda.continuar(planResuelto: false)
        #expect(segunda.paso == .descarga, "Con algo por aceptar, «Continuar» no lo da por hecho")
        segunda.continuar(planResuelto: true)
        segunda.continuar(planResuelto: true)
        #expect(segunda.pantalla == .resumen)
        #expect(segunda.progreso.completados == Set(PasoAsistentePrimeraEjecucion.allCases))
        #expect(!segunda.progreso.completado, "Llegar al resumen no es haber instalado nada")
        segunda.completar()
        #expect(!almacen(carpeta).quedaPendiente)
    }

    @Test("Saltar avanza sin darlo por hecho y volver retrocede")
    func saltarYVolver() {
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let sesion = almacen(carpeta, paso: .descarga)
        sesion.saltar()
        #expect(sesion.paso == .permisos)
        #expect(sesion.progreso.omitidos == [.descarga] && sesion.progreso.completados.isEmpty)
        sesion.volver()
        #expect(sesion.paso == .descarga)
        sesion.continuar(planResuelto: true)
        #expect(sesion.progreso.omitidos.isEmpty && sesion.progreso.completados == [.descarga])
    }

    @Test("El progreso tolera archivos rotos, versiones futuras y los pasos que ya no existen")
    func persistencia() throws {
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let repositorio = RepositorioProgresoAsistente(directorio: carpeta)
        try Data("no es json".utf8).write(to: repositorio.archivo)
        #expect(repositorio.cargar() == nil)
        try JSONEncoder().encode(ProgresoAsistentePrimeraEjecucion(version: 99)).write(to: repositorio.archivo)
        #expect(repositorio.cargar() == nil)

        try repositorio.guardar(ProgresoAsistentePrimeraEjecucion(paso: .permisos, usos: [.video]))
        #expect(repositorio.cargar()?.paso == .permisos)
        let permisos = try FileManager.default.attributesOfItem(atPath: repositorio.archivo.path)[.posixPermissions] as? NSNumber
        #expect(permisos?.intValue == 0o600)

        try Data("""
        {"version":1,"paso":"modeloInicial","completado":false,"silenciado":false,"usos":["conversar"],
         "motor":"mtplx","modelo":"modelo-x","omitidos":["motor"],"completados":["uso","almacenamiento"]}
        """.utf8).write(to: repositorio.archivo)
        let anterior = try #require(repositorio.cargar())
        #expect(anterior.paso == .descarga && anterior.usos == [.conversar])
        #expect(anterior.completados.contains(.uso))
    }

    // MARK: - Cuándo se abre sola

    private static func motores(_ estados: (String, String?)...) throws -> EstadoSeccionDatos<RespuestaMotores> {
        let filas = estados.enumerated().map { indice, motor in
            """
            {"id":"motor-\(indice)","version_instalada":\(motor.1.map { "\"\($0)\"" } ?? "null"),"version_disponible":null,
             "origen_oficial":null,"sha256":null,"estado":"\(motor.0)","salud":null,"modelos_compatibles":[],"modalidades":["texto"]}
            """
        }
        var lectura = EstadoSeccionDatos<RespuestaMotores>()
        lectura.fase = .listo
        lectura.valor = try JSONDecoder().decode(
            RespuestaMotores.self, from: Data("{\"version_contrato\":1,\"capturado\":\"\",\"error\":null,\"motores\":[\(filas.joined(separator: ","))]}".utf8))
        return lectura
    }

    private static func modelos(_ cuantos: Int, guardados: Bool = false, encendido: Bool = false) -> EstadoSeccionDatos<[FilaModelo]> {
        var lectura = EstadoSeccionDatos<[FilaModelo]>()
        lectura.valor = (0..<cuantos).map { indice in
            FilaModelo(modelo: ModeloSnapshot(
                idBackend: "modelo-\(indice)", nombre: "Modelo \(indice)", motor: "mlx", servidorPropio: false, activo: encendido && indice == 0,
                trabajando: false, ramGib: nil, usuarios: [], contexto: nil, vision: false, opcionesContexto: [],
                razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [], motores: [], motorElegido: nil,
                tokS: nil), medicion: nil)
        }
        lectura.fase = cuantos == 0 ? .vacio : .listo
        lectura.desdeInstantanea = guardados
        return lectura
    }

    @Test("Con un motor listo y un modelo se da por hecha, no se abre sola y no vuelve a preguntarse")
    func macQueYaFunciona() throws {
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let preparacion = PreparacionPuestaEnMarcha(motores: try Self.motores(("no instalado", nil), ("instalado, parado", "1.2")),
                                           modelos: Self.modelos(1, guardados: true))
        #expect(preparacion == .lista)
        #expect(!ReglasAsistentePrimeraEjecucion.debeAbrirseSolo(nil, preparacion: preparacion))
        let sesion = almacen(carpeta)
        sesion.darPorHechaSiYaFunciona(preparacion)
        #expect(!almacen(carpeta).quedaPendiente)
        // Sigue disponible: abrirla a mano empieza por el primer paso.
        sesion.irAPaso(.uso)
        #expect(sesion.pantalla == .pasos && sesion.paso == .uso)
    }

    /// Los estados que publicaba un Mac en uso, con el progreso que dejó una versión anterior.
    @Test("Con motores instalados, tres modelos y uno encendido no se abre, aunque nunca se terminara")
    func macEnUso() throws {
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try Data(#"{"completado":false,"completados":[],"omitidos":[],"paso":"uso","silenciado":false,"usos":[],"version":1}"#.utf8)
            .write(to: RepositorioProgresoAsistente(directorio: carpeta).archivo)
        let splash = ("bloqueado: #735 cerrado como completado, pero ninguna release posterior lo cita", "1.9.1")
        let todos = try Self.motores(("no instalado", nil), ("probado con un modelo real", "26.12.6"), splash,
                                     ("reprueba v0.40.25: la prueba no pasó", "v0.40.24"), ("actualizado de 0.8.7 a 0.8.8", "0.8.8"))
        for motores in [todos, try Self.motores(splash), .init()] {
            let preparacion = PreparacionPuestaEnMarcha(motores: motores, modelos: Self.modelos(3, encendido: true))
            #expect(preparacion == .lista)
            let sesion = almacen(carpeta)
            #expect(!ReglasAsistentePrimeraEjecucion.debeAbrirseSolo(sesion.progreso, preparacion: preparacion))
        }
        #expect(PreparacionPuestaEnMarcha(motores: todos, modelos: Self.modelos(3)) == .lista)
        almacen(carpeta).darPorHechaSiYaFunciona(.lista)
        #expect(!almacen(carpeta).quedaPendiente)   // el arranque siguiente ya no lo pregunta
    }

    @Test("Si falta el motor o el modelo se abre sola, salvo que se haya silenciado o terminado",
          arguments: [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado])
    func macSinNada(idioma: SeleccionIdiomaApp) throws {
        let registro = RegistroIdiomaActivo()
        registro.poner(idioma)
        try RegistroIdiomaActivo.$compartido.withValue(registro) { try comprobarMacSinNada() }
    }

    private func comprobarMacSinNada() throws {
        let sinMotor = PreparacionPuestaEnMarcha(motores: try Self.motores(("no instalado", nil)), modelos: Self.modelos(1))
        let motorRoto = PreparacionPuestaEnMarcha(motores: try Self.motores(("v0.47: la prueba no pasó (no respondió en 240 s)", "0.46")),
                                         modelos: Self.modelos(1))
        let sinModelo = PreparacionPuestaEnMarcha(motores: try Self.motores(("al día", "1.2")), modelos: Self.modelos(0))
        for preparacion in [sinMotor, motorRoto, sinModelo] {
            #expect(preparacion == .incompleta)
            #expect(ReglasAsistentePrimeraEjecucion.debeAbrirseSolo(nil, preparacion: preparacion))
            #expect(ReglasAsistentePrimeraEjecucion.debeAbrirseSolo(.init(paso: .descarga), preparacion: preparacion))
            for progreso in [ProgresoAsistentePrimeraEjecucion(silenciado: true), .init(completado: true)] {
                #expect(!ReglasAsistentePrimeraEjecucion.debeAbrirseSolo(progreso, preparacion: preparacion))
            }
        }
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let sesion = almacen(carpeta)
        sesion.darPorHechaSiYaFunciona(.incompleta)
        #expect(sesion.quedaPendiente)
    }

    @Test("Mientras no se sabe si este Mac funciona, no se abre ni se da por hecha")
    func sinComprobar() throws {
        var fallida = EstadoSeccionDatos<RespuestaMotores>()
        fallida.fase = .error("sin respuesta")
        let casos = [
            PreparacionPuestaEnMarcha(motores: .init(), modelos: .init()),
            PreparacionPuestaEnMarcha(motores: try Self.motores(("al día", "1.2")), modelos: .init()),
            PreparacionPuestaEnMarcha(motores: fallida, modelos: Self.modelos(1)),
            // Los motores se leen antes que los modelos: todavía puede haber uno encendido.
            PreparacionPuestaEnMarcha(motores: try Self.motores(("bloqueado: pendiente del banco", "1.9.1")), modelos: .init()),
            // La lectura guardada de la última vez puede ser anterior a lo que se instaló.
            PreparacionPuestaEnMarcha(motores: try Self.motores(("al día", "1.2")), modelos: Self.modelos(0, guardados: true)),
        ]
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let sesion = almacen(carpeta)
        for preparacion in casos {
            #expect(preparacion == .sinComprobar)
            #expect(!ReglasAsistentePrimeraEjecucion.debeAbrirseSolo(nil, preparacion: preparacion))
            sesion.darPorHechaSiYaFunciona(preparacion)
            #expect(sesion.quedaPendiente)
        }
    }

    // MARK: - Permisos

    @Test("Leer permisos nunca pide nada; pedir es una acción aparte")
    func permisosSoloALaPeticion() async {
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let permisos = PermisosFalsos()
        permisos.respuesta[.microfono] = .noSolicitado
        permisos.respuesta[.avisos] = .concedido
        let sesion = almacen(carpeta, permisos: permisos)

        #expect(permisos.pedidos.isEmpty)
        await sesion.leerPermisos()
        #expect(permisos.pedidos.isEmpty)
        #expect(permisos.leidos == PermisoBrida.allCases.count)
        #expect(sesion.estadoPermiso(.avisos) == .concedido)
        #expect(sesion.estadoPermiso(.microfono) == .noSolicitado)

        await sesion.pedirPermiso(.microfono)
        #expect(permisos.pedidos == [.microfono])
        #expect(sesion.estadoPermiso(.microfono) == .concedido)
    }

    @Test("La puesta en marcha ofrece abrir Ajustes tras pedir un permiso y limpia el aviso al revisar")
    func permisoPendienteOfreceAjuste() async throws {
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let permisos = PermisosFalsos()
        permisos.respuesta = [.accesibilidad: .noSolicitado]
        permisos.alPedir = [.accesibilidad: .noSolicitado]
        let sesion = almacen(carpeta, permisos: permisos)
        await sesion.leerPermisos()
        #expect(!sesion.debeOfrecerAjuste(.accesibilidad))
        #expect(sesion.avisoPermiso == nil)

        await sesion.pedirPermiso(.accesibilidad)
        #expect(sesion.estadoPermiso(.accesibilidad) == .noSolicitado)
        #expect(sesion.debeOfrecerAjuste(.accesibilidad))
        #expect(sesion.avisoPermiso == TextosZona02b.texto(
            "zona02b.primeraejecucionvistapuestaenmar.073",
            [String(describing: (PermisoBrida.accesibilidad.titulo.lowercased()))]))

        permisos.respuesta[.accesibilidad] = .concedido
        await sesion.leerPermisos()
        #expect(sesion.estadoPermiso(.accesibilidad) == .concedido)
        #expect(!sesion.debeOfrecerAjuste(.accesibilidad))
        #expect(sesion.avisoPermiso == nil)

        let vista = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/PrimeraEjecucion/VistaPuestaEnMarcha.swift"),
            encoding: .utf8)
        #expect(vista.contains("pendiente: sesion.debeOfrecerAjuste(permiso)"))
        #expect(vista.contains("if let aviso = sesion.avisoPermiso"))
    }

    @Test("Sin un ajuste que abrir, un permiso sin decidir se puede volver a pedir")
    func avisosSinDecidirSePidenOtraVez() async {
        let carpeta = temporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let permisos = PermisosFalsos()
        permisos.alPedir = [.avisos: .denegado]
        let sesion = almacen(carpeta, permisos: permisos)
        await sesion.pedirPermiso(.avisos)
        permisos.respuesta[.avisos] = .noSolicitado
        await sesion.leerPermisos()
        #expect(sesion.estadoPermiso(.avisos) == .noSolicitado)
        #expect(!sesion.debeOfrecerAjuste(.avisos))
    }

    @Test("El servicio real traduce los estados del sistema sin pedir nada")
    func servicioPermisosTraduce() {
        #expect(ServicioPermisosSistema.estadoMicrofono(.authorized) == .concedido)
        #expect(ServicioPermisosSistema.estadoMicrofono(.denied) == .denegado)
        #expect(ServicioPermisosSistema.estadoMicrofono(.restricted) == .denegado)
        #expect(ServicioPermisosSistema.estadoMicrofono(.notDetermined) == .noSolicitado)
        #expect(ServicioPermisosSistema.estadoAvisos(.permitido) == .concedido)
        #expect(ServicioPermisosSistema.estadoAvisos(.denegado) == .denegado)
        #expect(ServicioPermisosSistema.estadoAvisos(.sinDecidir) == .noSolicitado)
        #expect(ServicioPermisosSistema.estadoAvisos(.comprobando) == .desconocido)
        #expect(ServicioPermisosSistema.estadoAvisos(.desconocido) == .desconocido)
        // Las dos consultas que no abren diálogo devuelven un estado válido.
        #expect([EstadoPermisoBrida.concedido, .noSolicitado]
            .contains(ServicioPermisosSistema.estadoAccesibilidad()))
        #expect([EstadoPermisoBrida.concedido, .noSolicitado]
            .contains(ServicioPermisosSistema.estadoGrabacion()))
    }
}

@MainActor
final class PermisosFalsos: ServicioPermisosBrida {
    var leidos = 0
    var pedidos: [PermisoBrida] = []
    var respuesta: [PermisoBrida: EstadoPermisoBrida] = [:]
    var alPedir: [PermisoBrida: EstadoPermisoBrida] = [:]

    func estado(_ permiso: PermisoBrida) async -> EstadoPermisoBrida {
        leidos += 1
        return respuesta[permiso] ?? .desconocido
    }

    func pedir(_ permiso: PermisoBrida) async -> EstadoPermisoBrida {
        pedidos.append(permiso)
        let nuevo = alPedir[permiso] ?? .concedido
        respuesta[permiso] = nuevo
        return nuevo
    }
}
