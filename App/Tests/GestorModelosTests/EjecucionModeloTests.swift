//
//  EjecucionModeloTests.swift — ejecutar un modelo sin motor propio desde la app
//
//  El contrato se decodifica de una captura real del backend (`modelo_ejecucion_backend.json`). El almacén se
//  prueba con un cliente guionizado: sin procesos, sin red y sin modelos.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated final class ClienteEjecucionDoble: ClienteEjecucionModelo, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var _peticiones: [String] = []
    private var _modelo: ModeloEjecutable
    private var _estados: [TrabajoModelo]
    let errorInicio: ErrorModeloEjecucion?

    private let reciente: TrabajoModelo?

    init(modelo: ModeloEjecutable, reciente: TrabajoModelo? = nil, estados: [TrabajoModelo] = [], errorInicio: ErrorModeloEjecucion? = nil) {
        _modelo = modelo
        self.reciente = reciente
        _estados = estados
        self.errorInicio = errorInicio
    }

    var peticiones: [String] { cerrojo.withLock { _peticiones } }

    private func anotar(_ orden: String, _ cuerpo: (any Encodable)? = nil) throws {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let texto = try cuerpo.map { String(decoding: try codificador.encode($0), as: UTF8.self) } ?? ""
        cerrojo.withLock { _peticiones.append("\(orden) \(texto)") }
    }

    func verModelo(_ repo: String) async throws -> RespuestaModeloEjecutable {
        try anotar("ver")
        return cerrojo.withLock { RespuestaModeloEjecutable(modelo: _modelo, trabajo: reciente) }
    }

    func iniciarEjecucion(_ peticion: PeticionEjecucionModelo) async throws -> RespuestaTrabajoModelo {
        try anotar("iniciar", peticion)
        return RespuestaTrabajoModelo(trabajo: errorInicio == nil ? TrabajoModelo(id: "t1", estado: "en_curso") : nil,
                                      error: errorInicio)
    }

    func estadoEjecucion(_ id: String) async throws -> RespuestaTrabajoModelo {
        try anotar("estado")
        return cerrojo.withLock {
            RespuestaTrabajoModelo(trabajo: _estados.count > 1 ? _estados.removeFirst() : _estados.first)
        }
    }

    func cancelarEjecucion(_ id: String) async throws -> RespuestaTrabajoModelo {
        try anotar("cancelar")
        return RespuestaTrabajoModelo(trabajo: TrabajoModelo(id: id, estado: "cancelado"))
    }

    func autorizarCodigo(_ peticion: PeticionAutorizarCodigo) async throws -> RespuestaModeloEjecutable {
        try anotar("autorizar", peticion)
        return cerrojo.withLock {
            _modelo = ModeloEjecutable(repo: _modelo.repo, nombre: _modelo.nombre, ejecutable: true, estado: .lista,
                                       entradas: _modelo.entradas)
            return RespuestaModeloEjecutable(modelo: _modelo)
        }
    }

    func revocarCodigo(_ repo: String) async throws -> RespuestaModeloEjecutable {
        RespuestaModeloEjecutable(modelo: cerrojo.withLock { _modelo })
    }
}

@Suite("Ejecutar un modelo sin motor propio", .estadoDePruebaPropio)
@MainActor
struct EjecucionModeloTests {
    private static let texto = EntradaModelo(nombre: "texto", tipo: .texto, maximo: 100)
    private static let etiquetas = EntradaModelo(nombre: "etiquetas", tipo: .listaTextos, maximo: 40)
    private static let imagen = EntradaModelo(nombre: "imagen", tipo: .imagen, maximo: 1 << 20, formatos: ["image/png"])

    private func modelo(_ estado: EstadoEjecutable = .lista, entradas: [EntradaModelo],
                        codigo: CodigoModelo? = nil) -> ModeloEjecutable {
        ModeloEjecutable(repo: "org/modelo", nombre: "modelo", ejecutable: estado == .lista, estado: estado,
                         entradas: entradas, codigo: codigo)
    }

    private func almacen(_ cliente: ClienteEjecucionDoble,
                         firmador: FirmadorConversionDoble = FirmadorConversionDoble()) -> AlmacenEjecucionModelo {
        AlmacenEjecucionModelo(repo: "org/modelo", cliente: cliente, firmador: firmador, intervalo: .milliseconds(1))
    }

    private func esperar(_ condicion: () -> Bool) async throws {
        _ = await esperarConPlazo(cada: .milliseconds(5)) { condicion() }
        #expect(condicion())
    }

    // MARK: Contrato

    private func captura<T: Decodable>(_ clave: String, como: T.Type) throws -> T {
        let datos = try Fixture.datos("modelo_ejecucion_backend")
        let objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: try #require(objeto[clave])))
    }

    @Test("la respuesta real del backend se entiende entera")
    func contratoReal() throws {
        let filas = try captura("listar", como: RespuestaModelosEjecutables.self).modelos
        #expect(filas.map(\.estado) == [.cuarentena, .faltaAutorizacion, .lista, .lista])
        #expect(filas.allSatisfy { $0.ejecutable == ($0.motivo == nil) })
        let lista = try #require(try captura("ver_lista", como: RespuestaModeloEjecutable.self).modelo)
        #expect(lista.entradas?.map(\.tipo) == [.texto])
        #expect(lista.memoriaGib != nil && lista.licencia == "mit" && lista.codigo == nil)
        let codigo = try #require(try captura("ver_codigo", como: RespuestaModeloEjecutable.self).modelo?.codigo)
        #expect(codigo.archivos.map(\.ruta) == ["modeling_x.py"] && !codigo.autorizado && codigo.huella.count == 64)
        #expect(codigo.cerrados == ["nucleo.so"])
        let apartado = try #require(try captura("ver_cuarentena", como: RespuestaModeloEjecutable.self).modelo)
        #expect(apartado.estado == .cuarentena && apartado.codigo?.archivos.isEmpty == true && apartado.codigo?.huella.count == 64)
        #expect(try captura("entrada_mala", como: RespuestaTrabajoModelo.self).error?.codigo == "entrada")
        let trabajo = try #require(try captura("estado", como: RespuestaTrabajoModelo.self).trabajo)
        #expect(trabajo.terminado)
        #expect(trabajo.resultado == .etiquetas([.init(etiqueta: "positivo", puntuacion: 0.9)]))
        #expect(try captura("ver_con_resultado", como: RespuestaModeloEjecutable.self).trabajo == trabajo)
    }

    @Test("cada tipo de resultado tiene su caso", arguments: [
        (#"{"tipo":"texto","texto":"hola","puntuacion":null}"#, ResultadoModelo.texto("hola", puntuacion: nil)),
        (#"{"tipo":"entidades","elementos":[{"etiqueta":"PER","puntuacion":0.5,"texto":"Ada"}]}"#,
         .entidades([.init(etiqueta: "PER", puntuacion: 0.5, texto: "Ada")])),
        (#"{"tipo":"regiones","elementos":[{"etiqueta":"gato","puntuacion":0.5,"caja":[0,0.1,0.5,1]}]}"#,
         .regiones([.init(etiqueta: "gato", puntuacion: 0.5, caja: [0, 0.1, 0.5, 1])])),
        (#"{"tipo":"vector","dimension":2,"valores":[0.5,1]}"#, .vector([0.5, 1])),
        (##"{"tipo":"imagen","archivo":"/r/resultado.png","zonas":[{"etiqueta":"cielo","color":"#0a0b0c","puntuacion":null}]}"##,
         .imagen(archivo: "/r/resultado.png", zonas: [.init(etiqueta: "cielo", color: "#0a0b0c")])),
        (#"{"tipo":"audio","archivo":"/r/resultado.wav","zonas":[]}"#, .audio(archivo: "/r/resultado.wav")),
    ])
    func resultados(json: String, esperado: ResultadoModelo) throws {
        #expect(try JSONDecoder().decode(ResultadoModelo.self, from: Data(json.utf8)) == esperado)
    }

    @Test("un resultado desconocido se rechaza y un estado desconocido no se da por ejecutable")
    func desconocidos() throws {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ResultadoModelo.self, from: Data(#"{"tipo":"holograma"}"#.utf8))
        }
        #expect(try JSONDecoder().decode([EstadoEjecutable].self, from: Data(#"["otro"]"#.utf8)) == [.noCompatible])
    }

    // MARK: Flujo

    @Test("no ejecuta hasta tener todas las entradas y las manda por su tipo")
    func entradasTipadas() async throws {
        let cliente = ClienteEjecucionDoble(modelo: modelo(entradas: [Self.imagen, Self.etiquetas]),
                                            estados: [TrabajoModelo(id: "t1", estado: "completado", resultado: .etiquetas([]))])
        let almacen = almacen(cliente)
        await almacen.cargar()
        almacen.textos["etiquetas"] = " , \n"
        almacen.archivos["imagen"] = URL(fileURLWithPath: "/fotos/a.png")
        #expect(!almacen.puedeEjecutar)
        await almacen.ejecutar()
        #expect(!cliente.peticiones.contains { $0.hasPrefix("iniciar") })
        almacen.textos["etiquetas"] = "gato, perro\n pájaro "
        #expect(almacen.puedeEjecutar)
        await almacen.ejecutar()
        almacen.archivos["imagen"] = URL(fileURLWithPath: "/fotos/otra.png")
        #expect(almacen.imagenEjecutada?.path == "/fotos/a.png", "el resultado es de la imagen que se mandó")
        #expect(cliente.peticiones.contains(
            #"iniciar {"etiquetas":["gato","perro","pájaro"],"imagen":"/fotos/a.png","repo":"org/modelo"}"#))
        try await esperar { almacen.trabajo?.terminado == true }
        #expect(almacen.trabajo?.resultado == .etiquetas([]))
    }

    @Test("sigue la ejecución hasta el final y vuelve a leer la ficha")
    func seguimiento() async throws {
        let cliente = ClienteEjecucionDoble(modelo: modelo(entradas: [Self.texto]), estados: [
            TrabajoModelo(id: "t1", estado: "en_curso", fase: "cargando"),
            TrabajoModelo(id: "t1", estado: "completado", resultado: .texto("hecho", puntuacion: nil)),
        ])
        let almacen = almacen(cliente)
        await almacen.cargar()
        almacen.textos["texto"] = "hola"
        await almacen.ejecutar()
        #expect(almacen.enMarcha && !almacen.puedeEjecutar)
        try await esperar { cliente.peticiones.filter { $0.hasPrefix("ver") }.count == 2 }
        #expect(almacen.trabajo?.resultado == .texto("hecho", puntuacion: nil))
        let consultas = cliente.peticiones.count
        try await Task.sleep(for: .milliseconds(20))
        #expect(cliente.peticiones.count == consultas, "al terminar deja de preguntar")
    }

    @Test("al abrir la ficha se retoma la ejecución que ya estaba en marcha")
    func retomar() async throws {
        let cliente = ClienteEjecucionDoble(
            modelo: modelo(entradas: [Self.texto]), reciente: TrabajoModelo(id: "t7", estado: "en_curso", fase: "cargando"),
            estados: [TrabajoModelo(id: "t7", estado: "completado", resultado: .texto("hecho", puntuacion: nil))])
        let almacen = almacen(cliente)
        await almacen.cargar()
        #expect(almacen.enMarcha && !almacen.puedeEjecutar)
        try await esperar { almacen.trabajo?.terminado == true }
        #expect(almacen.trabajo?.resultado == .texto("hecho", puntuacion: nil))
    }

    @Test("un resultado que pidió otro no se pinta sobre la última imagen de esta hoja")
    func resultadoAjeno() async throws {
        let cliente = ClienteEjecucionDoble(
            modelo: modelo(entradas: [Self.imagen]), reciente: TrabajoModelo(id: "otro", estado: "completado", resultado: .regiones([])),
            estados: [TrabajoModelo(id: "t1", estado: "completado", resultado: .regiones([]))])
        let almacen = almacen(cliente)
        almacen.archivos["imagen"] = URL(fileURLWithPath: "/fotos/a.png")
        await almacen.cargar()
        #expect(almacen.trabajo?.id == "otro" && almacen.imagenEjecutada == nil)
        await almacen.ejecutar()
        #expect(almacen.imagenEjecutada != nil)
        try await esperar { almacen.trabajo?.terminado == true }
        await almacen.cargar()
        #expect(almacen.trabajo?.id == "otro" && almacen.imagenEjecutada == nil)
    }

    @Test("cancelar y un inicio rechazado dejan la hoja lista para otra")
    func cancelarYRechazo() async throws {
        let cliente = ClienteEjecucionDoble(modelo: modelo(entradas: [Self.texto]),
                                            estados: [TrabajoModelo(id: "t1", estado: "cancelado")])
        let almacen = almacen(cliente)
        await almacen.cargar()
        almacen.textos["texto"] = "hola"
        await almacen.ejecutar()
        await almacen.cancelar()
        #expect(almacen.trabajo?.estado == "cancelado" && almacen.puedeEjecutar)

        let lleno = ClienteEjecucionDoble(modelo: modelo(entradas: [Self.texto]),
                                          errorInicio: ErrorModeloEjecucion(codigo: "ocupado", mensaje: "Ya hay otra"))
        let otro = self.almacen(lleno)
        await otro.cargar()
        otro.textos["texto"] = "hola"
        await otro.ejecutar()
        #expect(otro.error == "Ya hay otra" && otro.trabajo == nil && otro.puedeEjecutar)
    }

    @Test("el código se permite firmando la huella de los archivos que se ven")
    func permiso() async throws {
        let codigo = CodigoModelo(archivos: [.init(ruta: "m.py", sha256: "ab", bytes: 3)], carpeta: "/m", huella: "h1",
                                  autorizado: false)
        let cliente = ClienteEjecucionDoble(modelo: modelo(.faltaAutorizacion, entradas: [Self.texto], codigo: codigo))
        let firmador = FirmadorConversionDoble()
        let almacen = almacen(cliente, firmador: firmador)
        await almacen.cargar()
        almacen.textos["texto"] = "hola"
        #expect(!almacen.puedeEjecutar)
        await almacen.autorizar(.trasClicExplicito(accion: "modelo.autorizar_codigo", huella: "h1"))
        #expect(firmador.firmadas().map(\.huella) == ["h1"])
        #expect(firmador.firmadas().map(\.accion) == ["modelo.autorizar_codigo"])
        #expect(cliente.peticiones.contains { $0.hasPrefix(#"autorizar {"confirmacion":{"confirmado":true,"firma":{"#) })
        #expect(almacen.puedeEjecutar)
    }
}
