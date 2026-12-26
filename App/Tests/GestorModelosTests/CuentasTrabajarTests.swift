// portabilidad: fixture sintético — programas y cuentas de mentira.
//
//  CuentasTrabajarTests.swift — trabajar con Claude Code o Codex: quién los elige, qué permiso hace falta y qué se dice
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

@Suite("Trabajar con la cuenta de la persona", .estadoCompartidoEnSerie)
@MainActor
struct CuentasTrabajarTests {
    private func leida(_ orden: OrdenTareas) throws -> [String: Any] {
        let entrada = try #require(try orden.entrada)
        return try #require(try JSONSerialization.jsonObject(with: entrada) as? [String: Any])
    }

    private func programa(_ nombre: String, instalado: Bool = true, sesion: Bool = true, permitido: Bool = false) throws -> ProgramaConCuenta {
        try JSONDecoder().decode(ProgramaConCuenta.self, from: Data(ProgramaDeMuestra.cuenta(nombre, instalado: instalado, sesion: sesion, permitido: permitido).utf8))
    }

    @Test("Una tarea suya no lleva modelo, y ni el programa ni el encargo pueden pasar por una opción")
    func ordenes() throws {
        let nueva = TareaNueva(carpeta: "/casa/web", encargo: "--yolo", modelo: "qwen4", programa: .claude)
        let crear = try leida(.crear(nueva))
        #expect(crear["programa"] as? String == "claude" && crear["modelo"] as? String == "")
        #expect(OrdenAgentes.tareas(.crear(nueva)).argumentos == ["agentes", "tareas", "crear", "--json-stdin"])
        let id = UUID(), corto = id.uuidString.lowercased()
        #expect(OrdenAgentes.tareas(.programa(id, .codex, modelo: "x")).argumentos == ["agentes", "tareas", "programa", corto, "codex"])
        #expect(OrdenAgentes.tareas(.programa(id, .omp, modelo: "qwen4")).argumentos == ["agentes", "tareas", "programa", corto, "omp", "qwen4"])
        #expect(!OrdenAgentes.tareas(.programa(id, .omp, modelo: "--x")).bienEscrita)
        #expect(!OrdenAgentes.cuentas(.permitir(.omp)).bienEscrita && OrdenAgentes.cuentas(.permitir(.claude)).bienEscrita)
        let sesion = RutaDeLaPersona.Sesion(camino: "/a:/b", cuentas: ["CLAUDE_CONFIG_DIR": "/casa/otra"])
        #expect(OrdenAgentes.cuentas(.ver(sesion)).argumentos == ["agentes", "cuentas", "ver", "--camino", "/a:/b", "--variable", "CLAUDE_CONFIG_DIR=/casa/otra"])
        let datos = DatosSesion(id: id, carpeta: URL(filePath: "/casa/web"), modelo: "qwen4", programa: .codex, pregunta: true)
        let orden = OrdenTerminal.deCuenta(datos, encargo: "--yolo ", brida: URL(filePath: "/brida"))
        #expect(orden.argumentos == ["agentes", "cuentas", "abrir", corto, "codex", "--pregunta", "--", "--yolo"])
        #expect(datos.modelo.isEmpty && !orden.nativo && !OrdenTerminal.tarea(datos, brida: URL(filePath: "/brida")).nativo)
    }

    @Test("Una sesión guardada por otra versión sigue siendo de OMP, y una con cuenta se recuerda con su programa")
    func guardadas() throws {
        let vieja = #"{"id":"\#(UUID().uuidString)","carpeta":"/casa/web","modelo":"a","pregunta":true,"usada":1,"numero":1}"#
        #expect(try JSONDecoder().decode(DatosSesion.self, from: Data(vieja.utf8)).con == .omp)
        let suya = DatosSesion(carpeta: URL(filePath: "/casa/web"), modelo: "", programa: .claude, pregunta: true)
        #expect(try JSONDecoder().decode(DatosSesion.self, from: JSONEncoder().encode(suya)).con == .claude)
    }

    @Test("Quien no los tiene ve solo sus modelos; el que no tiene la sesión abierta se ve y no se puede elegir")
    func conQuien() throws {
        let modelos = SemillaTareas.modelos
        func acciones(_ cuentas: [ProgramaConCuenta]) -> [AccionMenuBrida] {
            ConQuien.acciones(modelos: modelos, cuentas: cuentas, modelo: "qwen4-35b", programa: .omp) { _, _ in }
        }
        #expect(acciones([]).map(\.titulo) == modelos.map(\.nombre))
        #expect(acciones([try programa("claude", instalado: false, sesion: false)]).count == modelos.count)
        let todas = acciones([try programa("claude"), try programa("codex", sesion: false)])
        #expect(todas.suffix(2).map(\.habilitada) == [true, false])
        #expect(todas.suffix(2).map(\.titulo) == [TextosTareas.t("cuenta.con", "Claude Code"), TextosTareas.t("cuenta.sin-sesion", "Codex")])
        #expect(todas.filter(\.marcada).map(\.titulo) == ["Qwen4 35B"])
    }

    @Test("Para trabajar con ellos no hacen falta OMP ni ningún modelo, y la carpeta y lo que ya hay en ella mandan igual")
    func empezar() {
        func paso(_ enCopia: Bool = false, _ ocupante: String? = nil, _ problema: CarpetasTrabajar.Problema? = nil) -> PasoEmpezar {
            PasoEmpezar(programa: .falta(nil, conTern: false), lectura: .mirando, modelo: nil, carpeta: problema, encargo: "x", deCuenta: true, enCopia: enCopia, ocupante: ocupante)
        }
        #expect(paso() == .empezar && paso(true, "web") == .empezar)
        #expect(paso(false, "web") == .ocupada("web"))
        #expect(PasoEmpezar(programa: .falta(nil, conTern: false), modelo: nil, carpeta: nil) == .sinModelo, "con OMP, como siempre")
    }

    @Test("Una petición de fuera no puede elegir gastar el plan de la persona")
    func deFuera() {
        let con = SemillaTareas(defaults: DefaultsDePrueba.nuevo())
        defer { con.limpiar() }
        con.ventana.borrador.programa = .claude
        con.trabajar.recibir(PeticionTrabajar(encargo: "Haz algo"), origen: .fuera)
        #expect(con.ventana.borrador.programa == nil && con.trabajar.pregunta(de: con.ventana.borrador))
    }

    @Test("El permiso lo da y lo quita la persona, y lo que se enseña es lo que contesta el programa")
    func permiso() async throws {
        let con = SemillaTareas(defaults: DefaultsDePrueba.nuevo())
        defer { con.limpiar() }
        con.programa.poner(cuentas: "\"programas\":[\(ProgramaDeMuestra.cuenta("claude"))]")
        await con.tareas.cuentas.mirar()
        await con.tareas.cuentas.mirar()
        func veces(_ si: (OrdenAgentes) -> Bool) -> Int { con.programa.ordenes.count(where: si) }
        #expect(veces { if case .cuentas(.ver) = $0 { true } else { false } } == 1, "preguntárselo a cada uno cuesta: no se repite por mirar")
        #expect(!con.tareas.cuentas.puedeSolo(.claude))
        con.programa.poner(cuentas: "\"programas\":[\(ProgramaDeMuestra.cuenta("claude", permitido: true))]")
        await con.tareas.cuentas.dejarSolo(.claude, true)
        #expect(veces { $0 == .cuentas(.permitir(.claude)) } == 1 && con.tareas.cuentas.puedeSolo(.claude))
        con.programa.contestar { $0 == .cuentas(.retirar(.claude)) ? ProgramaDeMuestra.mal("sin_sitio", "No hay sitio") : nil }
        await con.tareas.cuentas.dejarSolo(.claude, false)
        #expect(con.tareas.cuentas.fallo == "No hay sitio" && con.tareas.cuentas.puedeSolo(.claude), "si no ha salido, sigue puesto y se dice")
    }

    @Test("Lo que le pasa a una se dice con su nombre, y lleva el botón que toca")
    func estados() throws {
        func una(_ que: String, dice: String? = nil, frase: String? = nil) throws -> TareaBrida {
            var muestra = TareaDeMuestra(modelo: "", fase: TareaDeMuestra.teEspera(que), frase: frase)
            muestra.mas = ["programa": "\"codex\"", "dice": dice.map { "\"\($0)\"" } ?? "null"]
            return try muestra.tarea
        }
        func estado(_ tarea: TareaBrida) -> EstadoTarea { PresentacionTareas.estado(tarea, entre: [tarea], nombre: { $0 }) }
        let cupo = try una("cupo", dice: "Try again at 3 PM", frase: "x")
        #expect(estado(cupo).titulo == TextosTareas.t("estado.cupo", "Codex") && estado(cupo).detalle == "Try again at 3 PM")
        #expect(PresentacionTareas.gesto(cupo, entre: [cupo]) == .seguir)
        let permiso = try una("permiso", dice: "rm -r x")
        #expect(estado(permiso).detalle == "rm -r x" && PresentacionTareas.gesto(permiso, entre: [permiso]) == .contestar)
        let empezar = try una("empezar", frase: "Empieza cuando digas")
        #expect(estado(empezar).detalle == "Empieza cuando digas" && PresentacionTareas.gesto(empezar, entre: [empezar]) == .empezar)
        let franja = AvisoTarea(empezar, estado: estado(empezar), entre: [empezar], remate: nil, encaja: nil, internet: nil, ahora: .now, enCambios: false, vista: false, porPedir: 0)
        #expect(franja.botones == [.gesto(.empezar)])
        #expect(GruposTareas([cupo, permiso, empezar]).esperan.count == 3)
        #expect(!FaseTarea.enEspera(motivo: "cuenta").vaAEmpezar, "con la cuenta parada, el Mac puede dormirse")
    }

    @Test("Lo que gasta de un plan no se cuenta como gratis ni como de este Mac")
    func gasto() throws {
        var local = TareaDeMuestra(gasto: (600, 4, 100, 0)), suya = TareaDeMuestra(modelo: "", gasto: (600, 3, 0, 0))
        suya.mas = ["programa": "\"claude\""]
        let (deAqui, deCuenta) = (try local.tarea, try suya.tarea)
        #expect(PresentacionTareas.gastoDeHoy([deCuenta]) == TextosTareas.t("resumen.hoy.cuenta", "3"))
        #expect(PresentacionTareas.gastoDeHoy([deAqui, deCuenta])?.hasSuffix(TextosTareas.t("resumen.hoy.y-cuenta", "3")) == true)
        let ficha = PresentacionTareas.gasto(try #require(deCuenta.gasto), de: .claude)
        #expect(ficha == TextosTareas.t("ficha.gasto.cuenta.sin-tokens", FormatoNumeros.duracion(600)), "no lo dice, y no se inventa")
        local.gasto = nil
        #expect(PresentacionTareas.recinto(.omp).isEmpty && PresentacionTareas.recinto(.codex).count == 2)
        #expect(PresentacionTareas.dondeTrabaja(deAqui) == TextosTareas.t("tarea.en-su-copia", "tienda-web"))
        #expect(PresentacionTareas.dondeTrabaja(deCuenta) == TextosTareas.t("tarea.en-su-copia.cuenta", "tienda-web", "Claude Code"), "lo que promete Brida solo es de su recinto")
    }

    @Test("Cambiar de un programa a otro para la tarea, la cambia y la devuelve a la cola")
    func cambiar() async throws {
        let muestra = TareaDeMuestra(), con = SemillaTareas([muestra], defaults: DefaultsDePrueba.nuevo())
        defer { con.limpiar() }
        await con.tareas.conciliar()
        await con.tareas.cambiar(muestra.id, a: .claude, "")
        let pedidas = con.programa.deTareas.filter { if case .conciliar = $0 { false } else { true } }
        #expect(pedidas.suffix(3) == [.gesto(.parar, muestra.id), .programa(muestra.id, .claude, modelo: ""), .gesto(.seguir, muestra.id)])
    }

    @Test("Una sesión en la carpeta cuenta cómo va por sus avisos, y al acabar se avisa")
    func sesionSuelta() async throws {
        let con = SemillaTareas(defaults: DefaultsDePrueba.nuevo())
        defer { con.limpiar() }
        final class Dicho { var senal = "trabajando" }
        let dicho = Dicho()
        con.trabajar.cadaCuantoSenales = .milliseconds(5)
        con.trabajar.leerSenales = { ids in
            let datos = #"{"sesiones":{"\#(ids.first?.uuidString.lowercased() ?? "")":{"en":"\#(dicho.senal)","desde":1,"frase":"Quiere esto"}}}"#
            return try JSONDecoder().decode(SenalesDeCuenta.self, from: Data(datos.utf8)).sesiones
        }
        con.ventana.borrador.elegir(carpeta: URL(filePath: "/casa/Proyectos/recetas-web", directoryHint: .isDirectory))
        con.ventana.borrador.encargo = "Ordena esto"
        con.ventana.borrador.programa = .claude
        let sesion = try #require(await con.trabajar.empezar(modelo: ""))
        #expect(con.motor.ordenes.last?.argumentos.dropFirst(3).first == sesion.id.uuidString.lowercased())
        try await con.esperar("trabaja") { sesion.programa == .trabajando(nil) }
        #expect(sesion.ocupacion == .trabaja)
        #expect(sesion.situacion(SemillaTareas.modelos) == .trabajando(nil), "no le falta ningún modelo")
        dicho.senal = "espera_permiso"
        try await con.esperar("pide permiso") { sesion.programa == .espera(.permiso, "Quiere esto") }
        dicho.senal = "terminado"
        try await con.esperar("acaba") { con.avisos.dichos.contains(.termina(sesion.id)) }
        dicho.senal = "algo de otra versión"
        try await con.esperar("no se sabe") { sesion.programa == .sinSenal }
        let aviso = AvisoSesion(.fallo("x"), modelo: "", programa: .claude)
        #expect(aviso.titulo.contains("Claude Code") && !aviso.titulo.contains("OMP"))
    }

    // MARK: Repartir

    private func reparto(_ partes: [PlanReparto.Parte], programa: ProgramaTrabajo = .omp) -> RepartoEncargo {
        let reparto = RepartoEncargo(encargo: "Todo", modelo: "qwen4", comun: TareaNueva(carpeta: "/casa/web", encargo: "Todo", modelo: "qwen4", programa: programa))
        reparto.poner(PlanReparto(tareas: partes))
        return reparto
    }

    @Test("El plan se puede cambiar sin descolocarlo, y no deja que unas esperen a otras en círculo")
    func plan() throws {
        let reparto = reparto([.init(titulo: "A", encargo: "a", archivos: ["x"]), .init(titulo: "B", encargo: "b", tras: [0], archivos: ["y"]),
                               .init(titulo: "C", encargo: "c", tras: [1, 9], archivos: ["y", "x"])])
        let ids = reparto.partes.map(\.id)
        #expect(reparto.puedenIrAntes(de: ids[0]).isEmpty && reparto.puedenIrAntes(de: ids[1]).map(\.titulo) == ["A"])
        #expect(reparto.chocan.isEmpty, "van una detrás de otra")
        reparto.partes[2].tras = []
        #expect(reparto.chocan == ["x", "y"])
        reparto.quitar(ids[0])
        #expect(reparto.plan.tareas.map(\.titulo) == ["B", "C"] && reparto.plan.tareas.allSatisfy(\.tras.isEmpty))
        reparto.partes[1].tras = [ids[1]]
        reparto.partes[1].programa = .codex
        let escrito = try leida(.crearVarias(reparto.plan, comun: TareaNueva(carpeta: "/casa/web", encargo: "", modelo: "qwen4")))
        let tareas = try #require(escrito["tareas"] as? [[String: Any]])
        #expect(tareas[1]["tras"] as? [Int] == [0] && tareas[1]["programa"] as? String == "codex")
        reparto.partes[0].encargo = " \n"
        #expect(!reparto.sePuede)
    }

    @Test("Hasta que la persona acepta no se crea nada, y si falla lo cambiado sigue ahí")
    func aceptar() async throws {
        let con = SemillaTareas(defaults: DefaultsDePrueba.nuevo())
        defer { con.limpiar() }
        con.programa.poner(cuentas: "\"programas\":[]", plan: SemillaTareas.planDeMuestra())
        let reparto = RepartoEncargo(encargo: "Todo", modelo: "qwen4", comun: TareaNueva(carpeta: "/casa/web", encargo: "Todo", modelo: "", programa: .claude))
        await reparto.pensar { try await con.tareas.cliente.repartir(carpeta: $0, encargo: $1, modelo: $2) }
        #expect(reparto.fase == .listo && reparto.partes.count == 3 && reparto.partes.allSatisfy { $0.programa == .claude })
        #expect(reparto.modeloDeOmp == "qwen4")
        func creadas() -> Int { con.programa.deTareas.count { if case .crearVarias = $0 { true } else { false } } }
        #expect(creadas() == 0)
        reparto.partes[0].titulo = "Otro nombre"
        con.programa.contestar { if case .tareas(.crearVarias) = $0 { ProgramaDeMuestra.mal("con_filtros", "Ahí no puede haber copias") } else { nil } }
        #expect(await !reparto.crear { try await con.tareas.crear($0, comun: $1) })
        #expect(reparto.falloAlCrear == "Ahí no puede haber copias" && reparto.partes[0].titulo == "Otro nombre")
        con.programa.contestar { if case .tareas(.crearVarias) = $0 { ProgramaDeMuestra.bien("\"creadas\":[]") } else { nil } }
        #expect(await reparto.crear { try await con.tareas.crear($0, comun: $1) })
        #expect(creadas() == 2)
        con.programa.contestar { if case .tareas(.repartir) = $0 { ProgramaDeMuestra.mal("plan_circulo", "Se esperan unas a otras") } else { nil } }
        await reparto.pensar { try await con.tareas.cliente.repartir(carpeta: $0, encargo: $1, modelo: $2) }
        #expect(reparto.fase == .fallo("Se esperan unas a otras"))
    }

    @Test("Del terminal de la persona se lee el camino y dónde tiene cada configuración, y nada más")
    func sesionDelTerminal() async throws {
        let hogar = FileManager.default.temporaryDirectory.appending(path: "cuentas-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: hogar, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: hogar) } catch {} }
        let shell = hogar.appending(path: "shell")
        try Data("#!/bin/sh\necho ruido\nexport PATH=/uno:/dos CLAUDE_CONFIG_DIR=/casa/otra CODEX_HOME=relativa ANTHROPIC_API_KEY=secreto\neval \"$4\"\n".utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        let sesion = await RutaDeLaPersona(cuenta: CuentaSistema(carpetaPersonal: hogar.path, usuario: "x", shell: shell.path), plazo: .seconds(20)).sesion()
        #expect(sesion == RutaDeLaPersona.Sesion(camino: "/uno:/dos", cuentas: ["CLAUDE_CONFIG_DIR": "/casa/otra"]))
    }
}
