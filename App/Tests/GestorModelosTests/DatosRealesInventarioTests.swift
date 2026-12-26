// portabilidad: fixture sintético — modelos, carpetas y medidas inventados con la forma de los reales
//
//  DatosRealesInventarioTests — un modelo de verdad enseña lo que Brida sabe de él
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Inventario con modelos reales", .estadoDePruebaPropio)
@MainActor
struct DatosRealesInventarioTests {
    private static let giga: Int64 = 1_073_741_824

    private func modelo(_ nombre: String = "Glimmer 1.5 (local, visión, INT4, 512K)", id: String = "glimmer-15",
                        motor: String? = "splash", ramGib: Double? = nil, vision: Bool = true) -> ModeloSnapshot {
        ModeloSnapshot(
            idBackend: id, nombre: nombre, motor: motor, servidorPropio: false, activo: false, trabajando: false,
            ramGib: ramGib, usuarios: [], contexto: nil, vision: vision, opcionesContexto: [], razonamiento: nil,
            razonamientoForzar: false, nivelesRazonamiento: [], motores: [], motorElegido: nil, tokS: nil)
    }

    private func fila(_ modelo: ModeloSnapshot, medidas: RespuestaMedidas? = nil, memoria: Double? = nil,
                      cargaManual: Bool = true) -> FilaModelo {
        FilaModelo(resumen: ResumenModelo.construir(modelo: modelo, medidas: medidas, pruebas: []),
                   medicion: nil, modalidades: ["texto"], memoriaPrevistaGib: memoria, cargaManual: cargaManual)
    }

    private func capacidad(cabe: Bool? = nil, necesita: Double? = nil, fuente: String? = nil,
                           calibrado: String? = nil, apagar: [String]? = nil) throws -> ModeloCapacidad {
        var memoria: [String: Any] = [:]
        memoria["fuente"] = fuente
        memoria["calibrado"] = calibrado
        var campos: [String: Any] = ["id": "glimmer-15", "cargado": false, "modelo_memoria": memoria,
                                     "memoria_a_contexto": [String: Any]()]
        campos["cabe_ahora"] = cabe
        campos["necesita_gib"] = necesita
        campos["apagar"] = apagar
        return try JSONDecoder().decode(ModeloCapacidad.self, from: JSONSerialization.data(withJSONObject: campos))
    }

    private func medidas(_ campos: [String: Any]) throws -> RespuestaMedidas {
        try JSONDecoder().decode(RespuestaMedidas.self, from: JSONSerialization.data(
            withJSONObject: ["glimmer-15": ["splash": campos]]))
    }

    private func inventario(total: Int64, modelos: [[String: Any]]) throws -> InventarioGestion {
        let lector = JSONDecoder()
        lector.keyDecodingStrategy = .convertFromSnakeCase
        return try lector.decode(InventarioGestion.self, from: JSONSerialization.data(withJSONObject: [
            "bytes_total": total, "modelos": modelos, "nota": NSNull(),
            "volumen": ["ruta": "/almacen", "total": 100 * Self.giga, "libre": 50 * Self.giga, "conectado": true] as [String: Any],
        ] as [String: Any]))
    }

    // MARK: Velocidad y memoria

    @Test("El uso real se enseña con su fecha y su programa cuando no hay benchmark")
    func usoReal() throws {
        let uso: [String: Any] = ["tipo": "uso-real", "estado": "ok", "motor": "splash", "modelo": "glimmer-15",
                                  "fecha": "2026-12-21T11:52:25+00:00", "peticiones": 18, "decode_tok_s_p50": 74.1]
        let presentacion = PresentacionRendimiento.de(fila(modelo(), medidas: try medidas(["uso-real": uso])))
        #expect(presentacion.origen == .usoReal)
        #expect(presentacion.principal == FormatoNumeros.tokS(74.1))
        let procedencia = try #require(presentacion.procedencia)
        #expect(procedencia.contains("Splash"))
        #expect(procedencia.contains(FormatoNumeros.fecha(texto: "2026-12-21T11:52:25+00:00")))

        // Un benchmark publicado sigue mandando sobre el uso.
        let benchmark: [String: Any] = ["tipo": "benchmark", "estado": "ok", "motor": "splash", "modelo": "glimmer-15",
                                        "fecha": "2026-12-19 10:00:00", "tok_s_mediana": 60.0]
        let conAmbos = PresentacionRendimiento.de(fila(modelo(), medidas: try medidas(["uso-real": uso, "benchmark": benchmark])))
        #expect(conAmbos.origen == .publicado)
        #expect(PresentacionRendimiento.de(fila(modelo())).origen == .sinDato)
    }

    @Test("La memoria dice si se midió, cuándo, o si está calculada")
    func procedenciaDeLaMemoria() throws {
        let prevista = fila(modelo(), memoria: 21)
        let medida = try #require(PresentacionTarjetaModelo.procedenciaMemoria(
            prevista, capacidad: try capacidad(fuente: "medido", calibrado: "2026-12-21 11:52:25"), medida: nil))
        #expect(medida.contains(FormatoNumeros.fecha(texto: "2026-12-21 11:52:25")))
        let calculada = try #require(PresentacionTarjetaModelo.procedenciaMemoria(
            prevista, capacidad: try capacidad(), medida: nil))
        #expect(calculada == TextosZona02c.t("modelo.memoria.calculada"))
        #expect(calculada != medida)
        #expect(PresentacionTarjetaModelo.procedenciaMemoria(fila(modelo()), capacidad: nil, medida: nil) == nil)
        #expect(PresentacionTarjetaModelo.procedenciaMemoria(fila(modelo(ramGib: 20)), capacidad: nil, medida: Date())
            == TextosZona02c.t("modelo.memoria.medida-ahora"))
    }

    // MARK: Botones

    @Test("Ningún botón apagado se queda sin motivo escrito")
    func encendidoSiempreExplicado() throws {
        let casos: [(EncendidoModelo, Bool)] = [
            (.de(cargaManual: false, capacidad: nil, fase: .listo, bloqueada: false), false),
            (.de(cargaManual: true, capacidad: try capacidad(cabe: true), fase: .listo, bloqueada: false), true),
            (.de(cargaManual: true, capacidad: try capacidad(cabe: true), fase: .listo, bloqueada: true), false),
            (.de(cargaManual: true, capacidad: try capacidad(cabe: false, necesita: 64), fase: .listo, bloqueada: false), false),
            (.de(cargaManual: true, capacidad: try capacidad(), fase: .listo, bloqueada: false), false),
            (.de(cargaManual: true, capacidad: nil, fase: .cargando, bloqueada: false), false),
        ]
        for (caso, puede) in casos {
            #expect(caso.puedeCargar == puede)
            #expect(caso.motivo?.isEmpty == false)
            #expect(!caso.reintentable)
        }
        #expect(casos[3].0.motivo?.contains(FormatoNumeros.gib(64)) == true)
        // Un modelo que Brida enciende sola lo dice, en vez de enseñar botones muertos.
        #expect(casos[0].0.motivo == TextosZona02c.t("modelo.encendido.solo"))
        let sinLectura = EncendidoModelo.de(cargaManual: true, capacidad: nil, fase: .error("sin respuesta"), bloqueada: false)
        #expect(sinLectura.reintentable && sinLectura.motivo?.isEmpty == false)
    }

    @Test("Si cabe apagando otro, el botón dice cuál y lo hace; en un lote no se apaga nada")
    func haciendoSitio() throws {
        let justo = try capacidad(cabe: false, necesita: 71.7, apagar: ["qwen4-35b-a3b"])
        let nombre = NombreModelo.presentable("qwen4-35b-a3b")
        let encendido = EncendidoModelo.de(cargaManual: true, capacidad: justo, fase: .listo, bloqueada: false)
        #expect(encendido.puedeCargar && encendido.titulo("Cargar") == "Apagar \(nombre) y cargar")
        #expect(encendido.motivo?.contains(FormatoNumeros.gib(71.7)) == true && encendido.motivo?.contains("cargarse otra vez") == true)
        #expect(PuertaCargaGuardia.apagando(justo) == [nombre])
        #expect(!PuertaCargaGuardia.habilita(cargado: false, capacidad: justo), "varias cargas seguidas se apagarían unas a otras")
        let dos = EncendidoModelo.de(cargaManual: true, capacidad: try capacidad(cabe: false, necesita: 90, apagar: ["a", "b"]),
                                     fase: .listo, bloqueada: false)
        #expect(dos.titulo("Cargar") == "Apagar 2 modelos y cargar")
        // Con sitio, o si ni apagando los demás cabe, todo sigue igual.
        #expect(EncendidoModelo.de(cargaManual: true, capacidad: try capacidad(cabe: true, apagar: []), fase: .listo, bloqueada: false)
            .titulo("Cargar") == "Cargar")
        #expect(!EncendidoModelo.de(cargaManual: true, capacidad: try capacidad(cabe: false, necesita: 900, apagar: []), fase: .listo,
                                    bloqueada: false).puedeCargar)
    }

    @Test("El Estudio ofrece apagar los que dice el servicio, que sabe cuáles mantiene encendidos la persona, y ninguno más")
    func sitioParaCrear() {
        func espera(_ causa: String?, apagar: [String]?) -> EsperaGenerar {
            EsperaGenerar(desde: nil, causa: causa, motivo: nil, necesitaGib: 30, libreGib: 5, ocupantes: [
                OcupanteEspera(id: "chico", nombre: "Chico", ocupaGib: 4, crecimientoGib: nil),
                OcupanteEspera(id: "grande", nombre: "Grande", ocupaGib: 40, crecimientoGib: nil),
                OcupanteEspera(nombre: "Sin id", ocupaGib: 90, crecimientoGib: nil)], apagar: apagar)
        }
        #expect(espera("memoria", apagar: ["grande"]).apagables.compactMap(\.id) == ["grande"])
        #expect(espera("memoria", apagar: ["grande", "chico"]).apagables.compactMap(\.id) == ["chico", "grande"])
        #expect(espera("memoria", apagar: []).apagables.isEmpty && espera("motor", apagar: nil).apagables.isEmpty)
        #expect(OrdenBackend.generarSitio.argumentos == ["generar", "sitio", "--json-stdin"])
    }

    @Test("Sin sus pesos, un modelo lo dice y no ofrece encenderse ni medirse",
          arguments: [(MotivoSinMedir.ausente, "modelo.encendido.sin-pesos"), (.sinRespuesta, "modelo.encendido.sin-disco")])
    func sinPesos(motivo: MotivoSinMedir, clave: String) throws {
        let cabe = try capacidad(cabe: true)
        let texto = TextosZona02c.t(clave)
        for (manual, veredicto) in [(false, nil), (true, cabe)] as [(Bool, ModeloCapacidad?)] {
            let encendido = EncendidoModelo.de(cargaManual: manual, capacidad: veredicto, fase: .listo,
                                               bloqueada: false, sinMedir: motivo)
            #expect(encendido == EncendidoModelo(motivo: texto))
        }
        #expect(!PuertaCargaGuardia.habilita(cargado: false, capacidad: cabe, sinMedir: motivo))
        #expect(PuertaCargaGuardia.motivo(capacidad: cabe, sinMedir: motivo) == texto)
        #expect(PestanaBenchmark.paraMedir(fila(modelo()), clave: "texto", sinMedir: motivo) == nil)
        // Uno que ya está en marcha se puede parar aunque sus archivos ya no estén.
        #expect(PuertaCargaGuardia.habilita(cargado: true, capacidad: nil, sinMedir: motivo))
    }

    @Test("No saber dónde guarda los pesos un motor no impide encender el modelo",
          arguments: [MotivoSinMedir.sinRuta, .estructural])
    func pesosDelMotor(motivo: MotivoSinMedir) throws {
        let cabe = try capacidad(cabe: true)
        #expect(EncendidoModelo.de(cargaManual: true, capacidad: cabe, fase: .listo, bloqueada: false, sinMedir: motivo).puedeCargar)
        #expect(PestanaBenchmark.paraMedir(fila(modelo()), clave: "texto", sinMedir: motivo) != nil)
    }

    @Test("Con un lote en marcha, un modelo cargado dice por qué no se puede parar")
    func paradaBloqueada() throws {
        let lote = TextosZona02c.t("modelo.encendido.lote")
        let cabe = try capacidad(cabe: true)
        let bloqueado = EncendidoModelo.de(cargaManual: true, capacidad: cabe, fase: .listo, bloqueada: true)
        #expect(bloqueado.nota(cargado: true, bloqueada: true) == lote)
        #expect(bloqueado.nota(cargado: false, bloqueada: true) == lote)
        let libre = EncendidoModelo.de(cargaManual: true, capacidad: cabe, fase: .listo, bloqueada: false)
        #expect(libre.nota(cargado: true, bloqueada: false) == nil)
        #expect(libre.nota(cargado: false, bloqueada: false) == libre.motivo)
    }

    @Test("Un modelo que Brida no sabe medir lo dice, en vez de parecer pendiente")
    func velocidadNoMedible() {
        let propia = FilaModelo(resumen: ResumenModelo.construir(modelo: modelo(), medidas: nil, pruebas: []),
                                ejecucion: ModeloEjecutable(repo: "ejemplo/modelo", nombre: "modelo", ejecutable: true, estado: .lista))
        let noMedible = TextosZona02c.t("modelo.velocidad-no-medible")
        let pendiente = TextosZona02c.t("modelo.sin-dato-velocidad")
        #expect(PresentacionTarjetaModelo.sinVelocidad(propia, clave: "texto") == noMedible)
        #expect(PresentacionTarjetaModelo.sinVelocidad(fila(modelo()), clave: "sfx") == noMedible)
        #expect(PresentacionTarjetaModelo.sinVelocidad(fila(modelo()), clave: "texto") == pendiente)
        #expect(PresentacionTarjetaModelo.sinVelocidad(fila(modelo()), clave: nil) == pendiente)
    }

    // MARK: Nombre y modalidades

    @Test("Un modelo sin motor propio no promete encenderse solo: dice con qué se ejecuta o qué le falta")
    func motivoSinMotorPropio() {
        func motivo(_ estado: EstadoEjecutable, _ ejecutable: Bool, instalado: Bool) -> String {
            EncendidoModelo.sinCargaManual(ModeloEjecutable(
                repo: "ejemplo/modelo", nombre: "modelo", ejecutable: ejecutable, estado: estado,
                motor: MotorEjecucion(id: "ejemplo", nombre: "Ejemplo", instalado: instalado)))
        }
        #expect(EncendidoModelo.sinCargaManual(nil) == "Se enciende solo al usarlo.")
        #expect(motivo(.motorHabitual, true, instalado: true) == "Se enciende solo al usarlo.")
        #expect(motivo(.lista, true, instalado: true) == "Se ejecuta con Ejemplo")
        #expect(motivo(.faltaMotor, false, instalado: false) == "Falta instalar Ejemplo, el motor de este modelo.")
    }

    @Test("Medir la velocidad solo se ofrece a un modelo con motor habitual")
    func medirSoloConMotorHabitual() {
        func pestana(_ estado: EstadoEjecutable?) -> PestanaBenchmark? {
            let fila = FilaModelo(resumen: ResumenModelo.construir(modelo: modelo(), medidas: nil, pruebas: []), ejecucion: estado.map {
                ModeloEjecutable(repo: "ejemplo/modelo", nombre: "modelo", ejecutable: $0 == .lista, estado: $0)
            })
            return PestanaBenchmark.paraMedir(fila, clave: "texto")
        }
        #expect(pestana(nil) != nil)
        #expect(pestana(.motorHabitual) == pestana(nil))
        #expect(pestana(.lista) == nil)
        #expect(pestana(.faltaMotor) == nil)
    }

    @Test("El nombre va limpio, sus datos pasan a etiquetas y el identificador no cambia")
    func nombreLimpio() {
        let glimmer = modelo()
        #expect(glimmer.nombreVisible == "Glimmer 1.5")
        #expect(glimmer.idBackend == "glimmer-15")
        let insignias = NombreModelo.visible(glimmer.nombre).insignias
        // El contexto del nombre es el que tenía al darlo de alta: el que usa puede ser otro.
        #expect(insignias.contains("INT4") && !insignias.contains("512K"))
        #expect(!insignias.contains { $0.lowercased() == "local" })
        #expect(InsigniasModelo.desde(id: "qwen4", nombre: "Qwen4 35B A3B (local, visión, 4 bits, 256K)").cuantizacion == "4 bits")
    }

    @Test("Un modelo Muse lleva el logo de Meta, por su nombre o por su organización")
    func logoDeMuse() {
        #expect(LogoProveedor.archivo(para: "Muse Glimmer 1.5 (local, visión, INT4, 512K)") == "meta")
        #expect(LogoProveedor.archivo(para: "meta-models/Glimmer-1.5") == "meta")
        // Una palabra que solo empieza igual no se lleva la marca.
        #expect(LogoProveedor.archivo(para: "Museo 1.5") == nil)
    }

    @Test("Un modelo que ve imágenes dice «Texto · Imagen»")
    func modalidades() {
        let doble = "\(PresentacionModalidad.titulo("texto")) · \(PresentacionModalidad.titulo("imagen"))"
        #expect(PresentacionModalidad.titulo(claves: ["texto"], vision: true) == doble)
        #expect(PresentacionModalidad.titulo(claves: ["multimodal"]) == doble)
        #expect(PresentacionModalidad.titulo(claves: ["texto", "imagen"], vision: true) == doble)
        #expect(PresentacionModalidad.titulo(claves: ["texto"]) == PresentacionModalidad.titulo("texto"))
        #expect(PresentacionModalidad.titulo(claves: [nil, " "]) == PresentacionModalidad.sinClasificar)
    }

    // MARK: Tamaño

    @Test("Un tamaño sin medir llega como desconocido con su causa, nunca como 0")
    func sinMedir() throws {
        let inventario = try inventario(total: 62 * Self.giga, modelos: [
            ["id": "a", "bytes_total": 62 * Self.giga, "bytes_liberables": 0, "protegido": false,
             "ruta": "/cache/models--org--a", "externo": true],
            ["id": "b", "bytes_total": NSNull(), "bytes_liberables": 0, "protegido": false, "sin_medir": "ausente"],
            ["id": "c", "bytes_total": NSNull(), "bytes_liberables": 0, "protegido": false, "sin_medir": "motivo_nuevo"],
        ])
        #expect(inventario.modelo("a")?.bytesTotal == 62 * Self.giga)
        #expect(inventario.modelo("a")?.externo == true)
        #expect(inventario.modelo("b")?.bytesTotal == nil)
        #expect(inventario.modelo("b")?.sinMedir == .ausente)
        #expect(inventario.modelo("c")?.sinMedir == .sinRuta)
        for motivo in MotivoSinMedir.allCases {
            #expect(!GestionModeloVista.causa(motivo).isEmpty)
            #expect(!PresentacionTarjetaModelo.sinMedir(motivo).contains("0 B"))
        }
    }

    @Test("Si solo falta una pieza, se da el tamaño de lo que hay y se nombra la que falta")
    func faltaUnaPieza() throws {
        let inventario = try inventario(total: 6 * Self.giga, modelos: [
            ["id": "a", "bytes_total": 6 * Self.giga, "bytes_liberables": 0, "protegido": false,
             "sin_medir": NSNull(), "faltan": ["borrador", "vision", "pieza_nueva"]],
            ["id": "b", "bytes_total": NSNull(), "bytes_liberables": 0, "protegido": false,
             "sin_medir": "ausente", "faltan": [String]()],
        ])
        let modelo = try #require(inventario.modelo("a"))
        #expect(modelo.sinMedir == nil)
        #expect(modelo.faltan == [.borrador, .vision, .otra])
        #expect(PresentacionTarjetaModelo.disco(modelo) == TextosZona02c.t("modelo.en-disco", FormatoNumeros.bytes(6 * Self.giga)))
        let faltan = try #require(PresentacionTarjetaModelo.piezasQueFaltan(modelo))
        #expect(faltan.contains(TextosZona02c.t("modelo.disco.sin-borrador")) && faltan.contains(TextosZona02c.t("modelo.disco.sin-vision")))
        #expect(GestionModeloVista.falta(sinMedir: nil, piezas: [.borrador]) == TextosZona02b.texto("zona02b.gestion.faltaborrador"))
        #expect(GestionModeloVista.falta(sinMedir: nil, piezas: []) == nil)
        #expect(PresentacionTarjetaModelo.disco(inventario.modelo("b")) == TextosZona02c.t("modelo.disco.ausente"))
        #expect(PresentacionTarjetaModelo.piezasQueFaltan(inventario.modelo("b")) == nil)
        #expect(PresentacionTarjetaModelo.disco(nil) == nil)
    }

    @Test("El total no cuenta dos veces los archivos que comparten dos modelos")
    func totalSinDuplicar() throws {
        // 20 + 20 con 15 compartidos: en disco hay 25.
        let inventario = try inventario(total: 25 * Self.giga, modelos: ["a", "b"].map {
            ["id": $0, "bytes_total": 20 * Self.giga, "bytes_liberables": 5 * Self.giga, "protegido": false] as [String: Any]
        })
        let filas = ["a", "b"].map { FilaTamanoInventario(id: $0, bytes: 20 * Self.giga) }
        #expect(PieInventarioTotal.calcular(filas, inventario: inventario).bytes == 25 * Self.giga)
        // Con un filtro puesto, el total solo puede hablar de lo que se ve.
        #expect(PieInventarioTotal.calcular([filas[0]], inventario: inventario).bytes == 20 * Self.giga)
    }

    // MARK: Ficha de origen

    @Test("Si la descripción no se pudo leer, la ficha no afirma que el modelo no necesite otros")
    func relacionesSinLeer() {
        #expect(!DescripcionModeloVista.conoceRelaciones(leida: false, bases: [], derivados: []))
        #expect(DescripcionModeloVista.conoceRelaciones(leida: false, bases: ["ejemplo/base"], derivados: []))
        #expect(DescripcionModeloVista.conoceRelaciones(leida: true, bases: [], derivados: []))
    }

    @Test("Se reconoce el repositorio por su nombre, su enlace o la carpeta de la caché")
    func referencias() {
        #expect(FichasVinculadas.referencia(" org/Modelo-1.5 ") == "org/Modelo-1.5")
        #expect(FichasVinculadas.referencia("https://huggingface.co/org/Modelo-1.5/tree/main") == "org/Modelo-1.5")
        #expect(FichasVinculadas.referencia("https://civitai.com/models/12345/nombre") == "civitai:12345")
        #expect(FichasVinculadas.referencia("civitai:12345") == "civitai:12345")
        for texto in ["", "Modelo", "https://ejemplo.org/org/modelo", "../../etc", "org/../x"] {
            #expect(FichasVinculadas.referencia(texto) == nil, "Aceptó «\(texto)»")
        }
        #expect(FichasVinculadas.repo(deRuta: "/almacen/hub/models--org--Modelo-1.5/snapshots/abc") == "org/Modelo-1.5")
        #expect(FichasVinculadas.repo(deRuta: "/almacen/modelos/Modelo-1.5") == nil)
        #expect(FichasVinculadas.repo(deRuta: nil) == nil)
    }

    @Test("La ficha vinculada se guarda y no pisa un archivo de una Brida más nueva")
    func vincular() throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("fichas-\(UUID().uuidString)")
        defer {
            do { try FileManager.default.removeItem(at: carpeta) } catch { Issue.record("No se pudo borrar el temporal") }
        }
        try FichasVinculadas.vincular("https://huggingface.co/org/uno", a: "uno", en: carpeta)
        try FichasVinculadas.vincular("org/dos", a: "dos", en: carpeta)
        #expect(FichasVinculadas.leer(en: carpeta).fichas == ["uno": "org/uno", "dos": "org/dos"])
        #expect(throws: FichasVinculadas.ErrorVincular.noReconocido) {
            try FichasVinculadas.vincular("nada", a: "uno", en: carpeta)
        }
        let archivo = carpeta.appendingPathComponent(FichasVinculadas.archivo)
        let futuro = Data(#"{"version": 99, "fichas": {"uno": "org/uno"}, "nuevo": true}"#.utf8)
        try futuro.write(to: archivo)
        #expect(throws: FichasVinculadas.ErrorVincular.versionPosterior) {
            try FichasVinculadas.vincular("org/tres", a: "tres", en: carpeta)
        }
        #expect(try Data(contentsOf: archivo) == futuro)
    }

    @Test("El repositorio que vincula la persona llega a la fila de su modelo")
    func fichaVinculadaEnLaFila() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "real_estado_app")
        let id = try #require(estado.modelos.first).idBackend
        let sinFicha = InventarioModelos.construir(FuentesInventario(estado: estado, motores: []))
        #expect(sinFicha.first { $0.modelo.idBackend == id }?.repo == nil)
        let conFicha = InventarioModelos.construir(FuentesInventario(
            estado: estado, motores: [], fichasVinculadas: [id: "org/glimmer"]))
        #expect(conFicha.first { $0.modelo.idBackend == id }?.repo == "org/glimmer")
    }
}
