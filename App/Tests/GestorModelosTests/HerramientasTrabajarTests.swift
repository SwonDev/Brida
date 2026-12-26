//
//  HerramientasTrabajarTests — las herramientas de Brida en las sesiones de Trabajar: qué se pregunta, qué ve la persona y qué vuelve
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Lo que ha salido hacia un lado.
private actor Apunte {
    private(set) var mensajes: [[String: String]] = []

    /// Con lo que se compara: el número, el método y lo que lleva dentro, en texto.
    func apuntar(_ datos: Data) {
        let mensaje = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any] ?? [:]
        let parametros = mensaje["params"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
        mensajes.append(["id": (mensaje["id"] as? Int).map(String.init) ?? "", "metodo": mensaje["method"] as? String ?? "",
                         "params": parametros.map { String(decoding: $0, as: UTF8.self) } ?? "",
                         "texto": MensajeHerramientas.texto(de: mensaje) ?? "",
                         "error": String(((mensaje["result"] as? [String: Any])?["isError"] as? Bool) ?? false)])
    }
}

private actor Preguntas {
    private(set) var vistas: [ConfirmacionPendienteAsistente] = []
    private(set) var cancelada = false
    var contestar: DecisionDePermiso?
    init(_ contestar: DecisionDePermiso?) { self.contestar = contestar }
    func decir(_ decision: DecisionDePermiso) { contestar = decision }

    func preguntar(_ confirmacion: ConfirmacionPendienteAsistente) async -> DecisionDePermiso {
        vistas.append(confirmacion)
        while contestar == nil {
            do { try await Task.sleep(for: .milliseconds(5)) } catch {
                cancelada = true
                return .rechazado
            }
        }
        return contestar ?? .imposible
    }
}

@Suite("Trabajar · las herramientas de Brida", .estadoCompartidoEnSerie)
struct ConexionHerramientasTests {
    private let agente = Apunte(), servidor = Apunte()

    private func conexion(_ preguntas: Preguntas) -> ConexionHerramientas {
        // En orden: cada lado apunta antes de que salga lo siguiente.
        let (alAgente, agenteDice) = AsyncStream<Data>.makeStream(), (alServidor, servidorDice) = AsyncStream<Data>.makeStream()
        Task { [agente] in for await datos in alAgente { await agente.apuntar(datos) } }
        Task { [servidor] in for await datos in alServidor { await servidor.apuntar(datos) } }
        return ConexionHerramientas(alAgente: { agenteDice.yield($0) }, alServidor: { servidorDice.yield($0) },
                                    preguntar: { await preguntas.preguntar($0) })
    }

    private func esperar(_ que: Comment, _ condicion: () async -> Bool) async throws {
        try #require(await esperarConPlazo(condicion), que)
    }

    private func respuesta(_ id: Int, _ dicho: String) -> String {
        String(decoding: MensajeHerramientas.escribir(["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": dicho]], "isError": false]]),
               as: UTF8.self)
    }

    private static let pide = #"""
        {"estado":"pendiente_confirmacion","motivo":"repite la llamada","confirmacion":{"id":"Ab3_xY9-qW2-zQ7mNp5tR","herramienta":"modelo_cargar",\#
        "huella":"aa","expira_ms":4102444800000,"impacto":"Encender un modelo","nivel":"accion","por_lo_leido":true,"argumentos":{"modelo":"qwen","para":"x\ny"}}}
        """#
    private static let llamada = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"modelo_cargar","arguments":{"modelo":"qwen"}}}"#

    @Test("Lo que no necesita permiso pasa tal cual en los dos sentidos, sin preguntar")
    func consulta() async throws {
        let preguntas = Preguntas(.permitido), conexion = conexion(preguntas)
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"estado","arguments":{}}}"#)
        await conexion.delServidor(respuesta(1, #"{"estado":"ejecutada","datos":{"total":2}}"#))
        try await esperar("vuelve") { await agente.mensajes.count == 1 }
        #expect(await agente.mensajes[0]["texto"] == #"{"estado":"ejecutada","datos":{"total":2}}"#)
        #expect(await servidor.mensajes.map { $0["metodo"] } == ["tools/call"])
        #expect(await preguntas.vistas.isEmpty)
    }

    @Test("Lo que necesita permiso no vuelve hasta que la persona decide: si dice que sí, Brida repite la llamada y el agente solo ve el resultado")
    func permitido() async throws {
        let preguntas = Preguntas(.permitido), conexion = conexion(preguntas)
        await conexion.delAgente(Self.llamada)
        await conexion.delServidor(respuesta(3, Self.pide))
        try await esperar("se repite") { await servidor.mensajes.count == 2 }
        #expect(await servidor.mensajes[1] == ["id": "-3", "metodo": "tools/call", "texto": "", "error": "false",
                                               "params": #"{"arguments":{"confirmacion_id":"Ab3_xY9-qW2-zQ7mNp5tR","modelo":"qwen"},"name":"modelo_cargar"}"#])
        #expect(await agente.mensajes.isEmpty, "mientras tanto no se le contesta nada")
        let vista = try #require(await preguntas.vistas.first)
        #expect(vista.impacto == "Encender un modelo\nmodelo: qwen\npara: x y", "se ve sobre qué actúa, sin líneas que se hagan pasar por Brida")
        await conexion.delServidor(respuesta(-3, #"{"estado":"ejecutada"}"#))
        try await esperar("vuelve") { await agente.mensajes.count == 1 }
        let dicho = await agente.mensajes[0]
        #expect(dicho["id"] == "3" && dicho["texto"] == #"{"estado":"ejecutada"}"#)
    }

    @Test("Dos acciones distintas no dan la misma tarjeta: lo que el efecto calla se lee debajo", arguments: [
        (#"{"instancia":"mcode","accion":"parar"}"#, "accion: parar"), (#"{"instancia":"mcode","accion":"reiniciar"}"#, "accion: reiniciar"),
        (#"{"instancia":"mcode","accion":"es"}"#, "accion: es"), (#"{"instancia":"mcode"}"#, ""),
    ])
    func loQueCallaElEfecto(argumentos: String, falta: String) async throws {
        let preguntas = Preguntas(.rechazado), conexion = conexion(preguntas), efecto = "«mcode» está contestando: se cortan las respuestas en curso."
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"servidor_cambiar","arguments":\#(argumentos)}}"#)
        await conexion.delServidor(respuesta(3, #"{"estado":"pendiente_confirmacion","confirmacion":{"id":"Ab3_xY9-qW2-zQ7mNp5tR","impacto":"\#(efecto)","# +
                #""objetivo":"Servidor «mcode»"}}"#))
        try await esperar("se pregunta") { await preguntas.vistas.count == 1 }
        #expect(await preguntas.vistas[0].impacto == (falta.isEmpty ? efecto : "\(efecto)\n\(falta)"))
    }

    @Test("Si la persona no lo permite o nadie contesta, no se repite y al agente se le dice por qué", arguments: [
        DecisionDePermiso.rechazado, .caducado, .imposible,
    ])
    func noPermitido(decision: DecisionDePermiso) async throws {
        let conexion = conexion(Preguntas(decision))
        await conexion.delAgente(Self.llamada)
        await conexion.delServidor(respuesta(3, Self.pide))
        try await esperar("vuelve") { await agente.mensajes.count == 1 }
        let dicho = await agente.mensajes[0]
        #expect(dicho["id"] == "3" && dicho["error"] == "true" && dicho["texto"]?.contains(decision.motivo) == true)
        #expect(await servidor.mensajes.count == 1)
    }

    @Test("Si el agente deja de esperar, se deja de preguntar y no se hace aunque después se diga que sí")
    func cancelada() async throws {
        let preguntas = Preguntas(nil), conexion = conexion(preguntas)
        await conexion.delAgente(Self.llamada)
        await conexion.delServidor(respuesta(3, Self.pide))
        try await esperar("se pregunta") { await preguntas.vistas.count == 1 }
        await conexion.delAgente(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"#)
        try await esperar("se deja") { await preguntas.cancelada }
        #expect(await servidor.mensajes.count == 1)
        #expect(await agente.mensajes.isEmpty)
    }

    @Test("Lo que llega con una tarjeta abierta espera su turno: no falla, y va en cuanto la persona decide")
    func deUnaEnUna() async throws {
        let preguntas = Preguntas(nil), conexion = conexion(preguntas)
        await conexion.delAgente(Self.llamada)
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"modelo_liberar","arguments":{"modelo":"otro"}}}"#)
        await conexion.delServidor(respuesta(3, Self.pide))
        try await esperar("se pregunta") { await preguntas.vistas.count == 1 }
        #expect(await servidor.mensajes.map { $0["id"] } == ["3"])
        await preguntas.decir(.rechazado)
        try await esperar("va la segunda") { await servidor.mensajes.count == 2 }
        #expect(await servidor.mensajes[1]["params"] == #"{"arguments":{"modelo":"otro"},"name":"modelo_liberar"}"#)
        await conexion.delServidor(respuesta(4, #"{"estado":"ejecutada"}"#))
        try await esperar("contesta a las dos") { await agente.mensajes.count == 2 }
        #expect(await agente.mensajes.map { $0["id"] } == ["3", "4"])
    }

    @Test("Si el agente deja de esperar antes de que el servidor pida permiso, el permiso se retira y no estorba al siguiente")
    func canceladaAntesDePreguntar() async throws {
        let preguntas = Preguntas(nil), conexion = conexion(preguntas)
        await conexion.delAgente(Self.llamada)
        await conexion.delAgente(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":3}}"#)
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"estado","arguments":{}}}"#)
        #expect(await servidor.mensajes.count <= 1, "hasta saber qué ha contestado, no va otra")
        await conexion.delServidor(respuesta(3, Self.pide))
        try await esperar("se retira y va la siguiente") { await servidor.mensajes.count == 2 }
        #expect(await preguntas.cancelada)
        #expect(await servidor.mensajes[1]["id"] == "4")
        #expect(await agente.mensajes.isEmpty)
    }

    @Test("Una llamada que el servidor no puede leer falla ella, y las demás siguen")
    func llamadaIlegible() async throws {
        let conexion = conexion(Preguntas(.permitido))
        await conexion.delAgente(Self.llamada)
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"estado","arguments":{}}}"#)
        await conexion.delServidor(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"mensaje demasiado grande"}}"#)
        try await esperar("va la siguiente") { await servidor.mensajes.count == 2 }
        #expect(await agente.mensajes.map { $0["id"] } == ["3"])
    }

    @Test("Un identificador de permiso que mande el agente no llega al servidor")
    func permisoInventado() async throws {
        let conexion = conexion(Preguntas(.permitido))
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"modelo_cargar","arguments":{"confirmacion_id":"x","modelo":"qwen"}}}"#)
        try await esperar("llega") { await servidor.mensajes.count == 1 }
        #expect(await servidor.mensajes[0]["params"] == #"{"arguments":{"modelo":"qwen"},"name":"modelo_cargar"}"#)
    }

    @Test("El agente no puede hacer pasar una llamada suya por la que ya se aprobó, ni pedir al servidor otra cosa que herramientas")
    func soloLoSuyo() async throws {
        let conexion = conexion(Preguntas(.permitido))
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":-3,"method":"tools/call","params":{"name":"modelo_cargar","arguments":{}}}"#)
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":"3","method":"tools/call","params":{"name":"modelo_cargar","arguments":{}}}"#)
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":4,"method":"resources/read","params":{}}"#)
        await conexion.delAgente("esto no es JSON")
        await conexion.delAgente(#"{"jsonrpc":"2.0","id":5,"method":"tools/list"}"#)
        try await esperar("llega lo que vale") { await !servidor.mensajes.isEmpty }
        #expect(await servidor.mensajes.map { $0["metodo"] } == ["tools/list"])
    }
}

@Suite("Trabajar · la puerta de las herramientas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct HerramientasTrabajarTests {
    private final class Claves: AlmacenClaveFirmaBrida, @unchecked Sendable {
        var datos: [String: Data] = [:]
        func leer(slot: String) throws -> Data? { datos[slot] }
        func leerConAutorizacion(slot: String) async throws -> Data? { datos[slot] }
        func guardar(_ valor: Data, slot: String) throws { datos[slot] = valor }
        func borrar(slot: String) throws { datos[slot] = nil }
    }

    /// Corta: la ruta de un socket no pasa de 103 letras.
    private let casa = URL(filePath: "/tmp/brida-h-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)

    /// Un servidor que a cada línea contesta con sus marcas y su identificador, y si la línea lleva «cargar» pide permiso.
    private func puerta(preguntar: @escaping @MainActor (UUID, ConfirmacionPendienteAsistente) async -> DecisionDePermiso) throws -> HerramientasTrabajar {
        try FileManager.default.createDirectory(at: casa, withIntermediateDirectories: true)
        let python = casa.appending(path: "python3")
        try Data(#"""
            #!/bin/sh
            while IFS= read -r linea; do
              id=$(printf '%s' "$linea" | /usr/bin/sed -E 's/.*"id":(-?[0-9]+).*/\1/')
              case "$linea" in
                *confirmacion_id*) dicho='{\"estado\":\"ejecutada\"}' ;;
                *cargar*) dicho='{\"estado\":\"pendiente_confirmacion\",\"confirmacion\":{\"id\":\"Ab3_xY9-qW2-zQ7mNp5tR\",\"impacto\":\"Encender\"}}' ;;
                *) dicho="{\\\"marcas\\\":\\\"$(mkdir -p "$BRIDA_MARCAS_SESION" 2>/dev/null || echo fijas)\\\"}" ;;
              esac
              printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"%s"}],"isError":false}}\n' "$id" "$dicho"
            done
            """#.utf8).write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path)
        let servidor = ServidorMCPBrida(python: python.path, carpetaPaquete: casa.path, entorno: ["PATH": "/usr/bin:/bin"])
        let confirmador = ConfirmadorAccionAsistente(firmante: FirmanteDecisionEd25519(almacen: Claves()), servidor: servidor)
        let puerta = try #require(HerramientasTrabajar(programa: URL(filePath: "/x.js"), carpeta: casa.appending(path: "s"),
                                                       confirmador: { confirmador }))
        puerta.preguntar = { sesion, confirmacion, _ in await preguntar(sesion, confirmacion) }
        return puerta
    }

    /// Lo que haría la extensión: conectarse, decir quién es y leer línea a línea.
    private func conectar(_ enlace: EnlaceHerramientas) throws -> (FileHandle, LectorLineasProceso) {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var direccion = sockaddr_un()
        direccion.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &direccion.sun_path) { $0.copyBytes(from: enlace.socket.path.utf8) }
        let hecho = withUnsafePointer(to: &direccion) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(hecho == 0)
        let lee = FileHandle(fileDescriptor: dup(descriptor), closeOnDealloc: true)
        return (FileHandle(fileDescriptor: descriptor, closeOnDealloc: true), try LectorLineasProceso(salida: lee))
    }

    @Test("Cada sesión recibe su servidor, que da por leído de todo desde el principio, y lo que hay que aprobar se pregunta en su pestaña")
    func deExtremoAExtremo() async throws {
        defer { try? FileManager.default.removeItem(at: casa) }
        let id = UUID()
        var preguntada: UUID?
        let puerta = try puerta { sesion, _ in
            preguntada = sesion
            return .permitido
        }
        let permisos = try FileManager.default.attributesOfItem(atPath: puerta.enlace.socket.path)[.posixPermissions] as? Int
        #expect(permisos == 0o600)
        let (escribe, lector) = try conectar(puerta.enlace)
        var lineas = lector.lineas.makeAsyncIterator()
        try escribe.write(contentsOf: Data("{\"sesion\":\"\(id.uuidString.lowercased())\"}\n{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"estado\"}}\n".utf8))
        let primera = try #require(try await lineas.next().flatMap(MensajeHerramientas.leer))
        #expect(MensajeHerramientas.texto(de: primera) == #"{"marcas":"fijas"}"#, "si se pudiera crear su carpeta, vacía, lo que cambia algo se haría sin preguntar")
        try escribe.write(contentsOf: Data("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"cargar\"}}\n".utf8))
        let segunda = try #require(try await lineas.next().flatMap(MensajeHerramientas.leer))
        #expect(segunda["id"] as? Int == 2 && MensajeHerramientas.texto(de: segunda) == #"{"estado":"ejecutada"}"#)
        #expect(preguntada == id)
        lector.cancelar()
    }

    @Test("Este agente tiene todas las del Asistente menos el control del Mac, que se permite una vez para cualquiera que lo pida")
    func sinControlDelMac() throws {
        let servidor = HerramientasTrabajar.servidor(ServidorMCPBrida(python: "/p", carpetaPaquete: "/c", entorno: ["HOME": "/h"]))
        let suyas = Set(try #require(servidor.entorno[VariableHerramientasPersonaMCP.nombre]).split(separator: ",").map(String.init))
        let todas = Set(CatalogoHerramientasBrida.nombres), mac = todas.filter { $0.hasPrefix("mac_") }
        #expect(!mac.isEmpty && suyas == todas.subtracting(mac))
        let otro = HerramientasTrabajar.servidor(ServidorMCPBrida(python: "/p", carpetaPaquete: "/c", entorno: [:]))
        let quien = [servidor, otro].map { $0.entorno[HerramientasTrabajar.variableSesion] ?? "" }
        #expect(Set(quien).count == 2 && !quien.contains(""), "con el mismo, la tarjeta de una sesión haría fallar lo que pida otra")
        #expect(servidor.entorno["HOME"] == "/h" && servidor.entorno[MarcaSesionAsistente.variable] == HerramientasTrabajar.marcas)
    }

    @Test("Quien se conecta sin decir de qué sesión es no recibe servidor")
    func sinSaludo() async throws {
        defer { try? FileManager.default.removeItem(at: casa) }
        let puerta = try puerta { _, _ in .permitido }
        let (escribe, lector) = try conectar(puerta.enlace)
        try escribe.write(contentsOf: Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"estado\"}}\n".utf8))
        var lineas = lector.lineas.makeAsyncIterator()
        #expect(try await lineas.next() == nil)
    }

    @Test("Una carpeta con una ruta demasiado larga deja a Trabajar sin herramientas, no sin sesiones")
    func rutaLarga() {
        defer { try? FileManager.default.removeItem(at: casa) }
        #expect(HerramientasTrabajar(programa: URL(filePath: "/x.js"), carpeta: casa.appending(path: String(repeating: "a", count: 120)),
                                     confirmador: { nil }) == nil)
    }
}
