//
//  AlmacenamientosConectadosTests.swift — almacenamientos en la app: lector, Inicio y nombre del
//  troncal
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Almacenamientos conectados en la app", .estadoDePruebaPropio)
struct AlmacenamientosConectadosTests {
    private static let contrato = """
    {"version":1,"fecha":"2026-12-07T12:00:00+01:00","almacenamientos":[
     {"id":"red:smbfs://192.0.2.10/DatosPrueba","nombre":"DatosPrueba","tipo":"red","detalle":"192.0.2.10",
      "ruta":"/Volumes/DatosPrueba","papeles":["troncal"],"libre_bytes":1400000000000,"total_bytes":1980000000000},
     {"id":"interno","nombre":"Disco del Mac","tipo":"interno","detalle":null,"ruta":"/",
      "papeles":["modelos_mac"],"libre_bytes":870000000000,"total_bytes":2000000000000}],
     "modelos":{},"motores":{}}
    """

    private func carpeta() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("almac03-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    @Test("El lector local: sin archivo es «ausente», con archivo la lista y si no es legible, error")
    func lectorLocal() throws {
        let raiz = try carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let lector = LectorArchivosLocalesSistema(raizEstado: { raiz })
        #expect(LecturaAlmacenamientos.leer(con: lector) == .ausente)
        try Data(Self.contrato.utf8).write(to: raiz.appendingPathComponent("almacenamientos.json"))
        let inventario = try #require(LecturaAlmacenamientos.leer(con: lector).inventario)
        #expect(inventario.almacenamientos.count == 2)
        try Data("{".utf8).write(to: raiz.appendingPathComponent("almacenamientos.json"))
        guard case .error = LecturaAlmacenamientos.leer(con: lector) else {
            Issue.record("Un archivo ilegible es un error visible, no un vacío")
            return
        }
    }

    @Test("Inicio muestra cada almacenamiento conectado y conserva el bloque de antes sin archivo")
    func inicioConAlmacenamientos() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_exito")
        let harnesses = try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito")
        let actividad = try Fixture.decodificar(RespuestaActividad.self, "actividad_exito")
        let disco = try JSONDecoder().decode(
            DatosDisco.self, from: Data(#"{"libre_gib":400,"total_gib":1000,"fecha":1764000000}"#.utf8))
        let inventario = try InventarioAlmacenamientos.decodificar(Data(Self.contrato.utf8))
        let troncal = NombreAlmacenamiento(nombreTroncal: "DatosPrueba")

        let sin = EnsambladorSalud.construir(
            estado: estado, motores: motores, harnesses: harnesses, actividad: actividad,
            disco: disco, vigilante: nil, nombreAlmacenamiento: troncal)
        #expect(sin.tarjetas.filter { $0.id.hasPrefix("almacenamiento:") }.isEmpty)
        #expect(DatosPanel.construir(salud: sin, modelos: .leidos([]), pruebas: [], nombreAlmacenamiento: troncal)
            .almacenamientos.isEmpty)

        let con = EnsambladorSalud.construir(
            estado: estado, motores: motores, harnesses: harnesses, actividad: actividad,
            disco: disco, vigilante: nil, nombreAlmacenamiento: troncal, almacenamientos: inventario)
        // El principal ya es la tarjeta «almacenamiento» de disco.json; el interno se añade.
        let interno = try #require(con.tarjetas.first { $0.id == "almacenamiento:interno" })
        #expect(interno.titulo == "Disco del Mac")
        #expect(!interno.detalle.contains("Disco del Mac"))
        #expect(interno.detalle.contains("interno") && interno.detalle.contains("modelos del Mac"))
        #expect(!con.tarjetas.contains { $0.id == "almacenamiento:red:smbfs://192.0.2.10/DatosPrueba" })
        let panel = DatosPanel.construir(salud: con, modelos: .leidos([]), pruebas: [], nombreAlmacenamiento: troncal)
        #expect(panel.almacenamientos.map(\.id) == ["red:smbfs://192.0.2.10/DatosPrueba", "interno"])
        #expect(InicioGaleria.detalleAlmacenamiento(panel.almacenamientos[0]).hasPrefix("libres de "))
        #expect(InicioGaleria.detalleAlmacenamiento(panel.almacenamientos[0]).hasSuffix("red · 192.0.2.10 · principal"))
    }

    /// El mismo contrato sin el principal: solo el disco interno está conectado.
    private static let sinPrincipal = """
    {"version":1,"almacenamientos":[
     {"id":"interno","nombre":"Disco del Mac","tipo":"interno","ruta":"/",
      "papeles":["modelos_mac"],"libre_bytes":870000000000,"total_bytes":2000000000000}]}
    """

    @Test("Lo guardado de un volumen desconectado no se dibuja y el aviso no inventa nombres")
    func volumenDesconectadoNoSeDibuja() throws {
        let conectados = try InventarioAlmacenamientos.decodificar(Data(Self.contrato.utf8))
        let soloInterno = try InventarioAlmacenamientos.decodificar(Data(Self.sinPrincipal.utf8))
        let troncal = NombreAlmacenamiento(nombreTroncal: "DatosPrueba")
        let sinTroncal = NombreAlmacenamiento(nombreTroncal: nil)

        // Sin archivo, como antes.
        #expect(VisibilidadDatosVolumen.decidir(rutaVolumen: "/Volumes/Viejo", inventario: nil, troncal: troncal)
            == .mostrar(nombre: nil))
        // Conectado: se muestra con su nombre real; el interno también por su ruta de datos.
        #expect(VisibilidadDatosVolumen.decidir(rutaVolumen: "/Volumes/DatosPrueba", inventario: conectados, troncal: troncal)
            == .mostrar(nombre: "DatosPrueba"))
        #expect(VisibilidadDatosVolumen.decidir(rutaVolumen: "/System/Volumes/Data", inventario: conectados, troncal: troncal)
            == .mostrar(nombre: "Disco del Mac"))
        // El almacén en la carpeta personal es el disco de este Mac; vacío, no figura en la lista y tampoco falta.
        #expect(VisibilidadDatosVolumen.decidir(rutaVolumen: "/Users/x/Brida", inventario: conectados, troncal: troncal)
            == .mostrar(nombre: "Disco del Mac"))
        #expect(VisibilidadDatosVolumen.decidir(rutaVolumen: "/", inventario: InventarioAlmacenamientos(almacenamientos: []),
                                                troncal: sinTroncal) == .mostrar(nombre: nil))
        // Un `/Volumes/X` ausente no lo cubre el interno montado en «/».
        let ausente = VisibilidadDatosVolumen.decidir(rutaVolumen: "/Volumes/Viejo", inventario: conectados, troncal: troncal)
        #expect(!ausente.seMuestra)
        // Con el principal conectado no se dice que falte.
        if case .desconectado(let aviso) = ausente {
            #expect(!aviso.contains("DatosPrueba no está conectado"))
            #expect(!aviso.contains("Viejo"))
        }
        // Principal desconectado: lo nombra; sin principal configurado, texto sin nombre.
        #expect(VisibilidadDatosVolumen.decidir(rutaVolumen: "/Volumes/DatosPrueba", inventario: soloInterno, troncal: troncal)
            == .desconectado(aviso: "DatosPrueba no está conectado: su inventario aparece al conectarlo."))
        #expect(VisibilidadDatosVolumen.decidir(rutaVolumen: nil, inventario: soloInterno, troncal: sinTroncal)
            == .desconectado(aviso: "Lo guardado es de un disco que no está conectado."))
    }

    @Test("Inicio no pinta las cifras de disco.json si el principal no está conectado")
    func inicioSinPrincipalConectado() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_exito")
        let harnesses = try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito")
        let actividad = try Fixture.decodificar(RespuestaActividad.self, "actividad_exito")
        let disco = try JSONDecoder().decode(
            DatosDisco.self, from: Data(#"{"libre_gib":324.1,"total_gib":1907.5,"fecha":1764000000}"#.utf8))
        let soloInterno = try InventarioAlmacenamientos.decodificar(Data(Self.sinPrincipal.utf8))
        let troncal = NombreAlmacenamiento(nombreTroncal: "DatosPrueba")
        let salud = EnsambladorSalud.construir(
            estado: estado, motores: motores, harnesses: harnesses, actividad: actividad,
            disco: disco, vigilante: nil, nombreAlmacenamiento: troncal, almacenamientos: soloInterno)
        let principal = try #require(salud.tarjetas.first { $0.id == "almacenamiento" })
        #expect(principal.valor == "No conectado")
        #expect(!salud.tarjetas.contains { $0.valor.contains("324") || $0.detalle.contains("1907") })
        #expect(!salud.tarjetas.contains { $0.titulo.contains("DiscoTrabajo") || $0.detalle.contains("DiscoTrabajo") })
        let panel = DatosPanel.construir(salud: salud, modelos: .leidos([]), pruebas: [], nombreAlmacenamiento: troncal)
        #expect(panel.hayInventario)
        #expect(panel.almacenamientos.map(\.id) == ["interno"])
        #expect(panel.avisoAlmacenamiento == "DatosPrueba no está conectado: su inventario aparece al conectarlo.")
    }

    @Test("El disco de este Mac se reconoce como principal aunque la configuración no guarde su identificador")
    func discoDelMacSinIdentificador() {
        let mac = AlmacenamientoConectado(id: "AABB-CCDD", nombre: "Macintosh HD", tipo: .interno, detalle: nil, ruta: "/",
                                          papeles: [], libreBytes: 1, totalBytes: 2)
        #expect(mac.esTroncal(de: NombreAlmacenamiento(nombreTroncal: "Macintosh HD", rutaTroncal: "/")))
        #expect(!mac.esTroncal(de: NombreAlmacenamiento(nombreTroncal: "DatosPrueba", rutaTroncal: "/Volumes/DatosPrueba")))
    }

    /// Este Mac como almacén: ni recién elegido (la lista guardada es anterior) ni sin su carpeta se pide conectarlo.
    @Test("Con el almacén en este Mac Inicio nunca dice que esté desconectado")
    func inicioConElAlmacenEnEsteMac() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_exito")
        let harnesses = try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito")
        let actividad = try Fixture.decodificar(RespuestaActividad.self, "actividad_exito")
        let esteMac = NombreAlmacenamiento(nombreTroncal: "Macintosh HD", idTroncal: "AABB-CCDD", rutaTroncal: "/")
        func aviso(disco: String) throws -> String? {
            let salud = EnsambladorSalud.construir(
                estado: estado, motores: motores, harnesses: harnesses, actividad: actividad,
                disco: try JSONDecoder().decode(DatosDisco.self, from: Data(disco.utf8)), vigilante: nil,
                nombreAlmacenamiento: esteMac, almacenamientos: InventarioAlmacenamientos(almacenamientos: []))
            return DatosPanel.construir(salud: salud, modelos: .leidos([]), pruebas: [], nombreAlmacenamiento: esteMac)
                .avisoAlmacenamiento
        }
        #expect(try aviso(disco: #"{"conectado":true,"nombre":"Macintosh HD","libre_gib":870,"total_gib":2000,"fecha":1}"#) == nil)
        #expect(try aviso(disco: #"{"conectado":false,"nombre":"Macintosh HD","fecha":1}"#)
            == "No encuentro la carpeta de modelos en este Mac: sus cifras aparecerán cuando vuelva a su sitio.")
    }

    @Test("Los almacenamientos se describen en el idioma de la interfaz", .estadoDePruebaPropio, arguments: [
        ("es", "interno", "principal · modelos del Mac", "2 conectados", "Desde Macintosh HD · motor en Macintosh HD"),
        ("en", "internal", "main · Mac models", "2 connected", "From Macintosh HD · engine on Macintosh HD"),
        ("zh-Hans", "内置", "主存储 · 这台 Mac 上的模型", "已连接 2 个", "来自 Macintosh HD · 引擎位于 Macintosh HD"),
    ])
    func descripcionTraducida(codigo: String, tipo: String, papeles: String, conteo: String, origen: String) {
        _ = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: codigo), activar: true)
        let mac = AlmacenamientoConectado(id: "interno", nombre: "Macintosh HD", tipo: .interno, detalle: nil, ruta: "/",
                                          papeles: [.troncal, .modelosMac], libreBytes: 1, totalBytes: 2)
        let disco = AlmacenamientoConectado(id: "x", nombre: "Otro", tipo: .externo, detalle: nil, ruta: "/Volumes/Otro",
                                            papeles: [], libreBytes: 1, totalBytes: 2)
        let desde = OrigenAlmacenamiento(almacenamiento: "interno", ruta: nil)
        let inventario = InventarioAlmacenamientos(almacenamientos: [mac, disco], modelos: ["m": desde], motores: ["e": desde])
        #expect(mac.tipoLegible == tipo)
        #expect(mac.papelesTexto == papeles)
        #expect(inventario.conteoTexto == conteo)
        #expect(inventario.lineaOrigen(modelo: "m", motor: "e", troncal: NombreAlmacenamiento(nombreTroncal: nil)) == origen)
    }

    @Test("Un almacén sin estrenar crea la carpeta de la galería; sin almacén no se crea nada")
    func galeriaDeUnAlmacenNuevo() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("galeria-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let galeria = raiz.appendingPathComponent("generaciones", isDirectory: true)
        #expect(GaleriaGeneraciones.preparar(galeria))
        #expect(FileManager.default.fileExists(atPath: galeria.path))
        #expect(!GaleriaGeneraciones.preparar(raiz.appendingPathComponent("sin-disco/AI/generaciones", isDirectory: true)))
        #expect(!FileManager.default.fileExists(atPath: raiz.appendingPathComponent("sin-disco").path))
        #expect(!GaleriaGeneraciones.preparar(URL(fileURLWithPath: "/dev/null", isDirectory: true)))
    }

    @Test("Un mismo volumen con dos formas de id es una fila; sin_verificar se ve y no se limpia")
    func dedupYSinVerificar() throws {
        let contrato = """
        {"almacenamientos":[
         {"id":"red:smbfs://192.0.2.10/datosprueba","nombre":"DatosPrueba","tipo":"red","ruta":"/Volumes/DatosPrueba",
          "papeles":["sin_verificar"],"libre_bytes":1,"total_bytes":2},
         {"id":"red:smbfs://192.0.2.10/DatosPrueba","nombre":"DatosPrueba 1","tipo":"red","ruta":"/Volumes/DatosPrueba-1",
          "papeles":["troncal"],"libre_bytes":1,"total_bytes":2},
         {"id":"AABB-CCDD","nombre":"Uno","tipo":"externo","ruta":"/Volumes/Uno","papeles":["papel_futuro"],
          "libre_bytes":1,"total_bytes":2},
         {"id":"aabb-ccdd","nombre":"Uno bis","tipo":"externo","ruta":"/Volumes/Uno","papeles":[],
          "libre_bytes":1,"total_bytes":2}]}
        """
        let inventario = try InventarioAlmacenamientos.decodificar(Data(contrato.utf8))
        #expect(inventario.almacenamientos.map(\.nombre) == ["DatosPrueba", "Uno"])
        // Un papel desconocido no descarta la entrada: solo se ignora el papel.
        #expect(inventario.almacenamientos[1].papeles.isEmpty)
        let red = inventario.almacenamientos[0]
        #expect(red.sinVerificar)
        #expect(red.papelesTexto == "conectado · sin verificar")
        // Sin el papel `troncal`, el troncal configurado se reconoce por su identificador.
        let troncal = NombreAlmacenamiento(nombreTroncal: "DatosPrueba", idTroncal: "red:smbfs://192.0.2.10/DatosPrueba",
                                           rutaTroncal: "/Volumes/DatosPrueba")
        #expect(inventario.troncalConectado(troncal))
        let visibilidad = VisibilidadDatosVolumen.decidir(rutaVolumen: "/Volumes/DatosPrueba", inventario: inventario,
                                                          troncal: troncal)
        #expect(visibilidad == .sinVerificar(nombre: "DatosPrueba"))
        #expect(visibilidad.seMuestra && !visibilidad.permiteLimpieza)
        // Nunca dice «no está conectado» de un volumen montado.
        #expect(!VisibilidadDatosVolumen.avisoDesconectado(inventario: inventario, troncal: troncal)
            .contains("DatosPrueba no está conectado"))
    }

    @Test("Con el almacén en este Mac, Inicio dice que falta la carpeta, no que el disco esté desconectado",
          arguments: [("es", "Falta la carpeta"), ("en", "Folder missing"), ("zh-Hans", "文件夹缺失")])
    func inicioSinCarpetaEnEsteMac(idioma: String, valor: String) throws {
        let ausente = try JSONDecoder().decode(
            DatosDisco.self, from: Data(#"{"conectado":false,"nombre":"Macintosh HD","fecha":1}"#.utf8))
        let troncal = NombreAlmacenamiento(nombreTroncal: "Macintosh HD", rutaTroncal: "/")
        let salud = EnsambladorSalud.construir(
            estado: try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito"),
            motores: try Fixture.decodificar(RespuestaMotores.self, "motores_exito"),
            harnesses: try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito"),
            actividad: try Fixture.decodificar(RespuestaActividad.self, "actividad_exito"),
            disco: ausente, vigilante: nil, nombreAlmacenamiento: troncal)
        let tarjeta = try #require(salud.tarjetas.first { $0.id == "almacenamiento" })
        #expect(tarjeta.ausencia == .faltaLaCarpeta)
        #expect(FormatoNumeros.textoCatalogo("core.almacen.valor.falta-carpeta", locale: Locale(identifier: idioma)) == valor)
        let panel = DatosPanel.construir(salud: salud, modelos: .leidos([]), pruebas: [], nombreAlmacenamiento: troncal)
        #expect(panel.avisoAlmacenamiento == tarjeta.detalle)
    }

    @Test("El mismo repositorio en dos bibliotecas son dos filas distintas")
    func repositorioEnDosBibliotecas() throws {
        let carpetas = try JSONDecoder().decode([EntradaAlmacenamiento].self, from: Data("""
        [{"repo": "org/mismo", "ruta": "/Volumes/A/AI/huggingface/hub/models--org--mismo", "bytes": 1},
         {"repo": "org/mismo", "ruta": "/Volumes/B/AI/huggingface/hub/models--org--mismo", "bytes": 1}]
        """.utf8))
        #expect(Set(carpetas.map(\.id)).count == 2)
        #expect(Set(carpetas.map(\.titulo)) == ["org/mismo"])
    }

    @Test("disco.json: el rótulo es su nombre y con conectado false no hay cifras")
    func discoConNombre() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app_exito")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_exito")
        let harnesses = try Fixture.decodificar(RespuestaHarnesses.self, "harnesses_exito")
        let actividad = try Fixture.decodificar(RespuestaActividad.self, "actividad_exito")
        let troncal = NombreAlmacenamiento(nombreTroncal: "DatosPrueba")
        func salud(_ json: String) throws -> SaludInicio {
            EnsambladorSalud.construir(
                estado: estado, motores: motores, harnesses: harnesses, actividad: actividad,
                disco: try JSONDecoder().decode(DatosDisco.self, from: Data(json.utf8)),
                vigilante: nil, nombreAlmacenamiento: troncal)
        }
        let ajeno = try salud(#"{"conectado":true,"nombre":"Disco del Mac","libre_gib":870,"total_gib":2000,"fecha":1}"#)
        #expect(ajeno.tarjetas.first { $0.id == "almacenamiento" }?.titulo == "Disco del Mac")
        let ausente = try salud(#"{"conectado":false,"nombre":"DatosPrueba","fecha":1}"#)
        let tarjeta = try #require(ausente.tarjetas.first { $0.id == "almacenamiento" })
        #expect(tarjeta.valor == "No conectado")
        #expect(!ausente.tarjetas.contains { $0.valor.contains("GB") && $0.id == "almacenamiento" })
        #expect(ausente.disco == nil)
        let panel = DatosPanel.construir(salud: ausente, modelos: .leidos([]), pruebas: [], nombreAlmacenamiento: troncal)
        #expect(panel.discoTotal == 0)
        #expect(panel.avisoAlmacenamiento?.hasPrefix("DatosPrueba no está conectado") == true)
    }

    @Test("Una ruta bajo /Volumes solo cuenta si la contiene un almacenamiento conectado distinto de «/»")
    func rutaConectada() throws {
        let inventario = try InventarioAlmacenamientos.decodificar(Data(Self.contrato.utf8))
        #expect(inventario.rutaConectada("/Volumes/DatosPrueba/AI/huggingface/hub"))
        #expect(!inventario.rutaConectada("/Volumes/DiscoTrabajo/AI/huggingface/hub"))
        #expect(!inventario.rutaConectada("/Volumes/DatosPruebaViejo/x"))
        #expect(inventario.rutaConectada("/Users/prueba/AI/modelos-mac/qwen"))
    }

    @Test("Las vistas de almacenamiento no fijan el literal DiscoTrabajo en sus textos")
    func sinLiteralAlmacenamiento() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        let literal = try Regex(#""[^"\n]*DiscoTrabajo[^"\n]*""#)
        for archivo in ["VistaAlmacenamiento.swift", "VistaAlmacenamiento+Conectados.swift", "Visual/InicioGaleria.swift"] {
            let texto = try String(contentsOf: raiz.appendingPathComponent(archivo), encoding: .utf8)
            #expect(texto.firstMatch(of: literal) == nil, "\(archivo) escribe DiscoTrabajo en un texto")
            #expect(!texto.contains("\"Montado\""), "\(archivo) usa «Montado» en vez de «Conectado»")
        }
    }

    @Test("El nombre del troncal se relee solo si el archivo de configuración cambió")
    func revalidarNombre() throws {
        // `revalidar` sin cambios devuelve lo mismo que `actual` y no lanza.
        let antes = NombreAlmacenamiento.actual
        #expect(NombreAlmacenamiento.revalidar() == antes)
        let raiz = try carpeta()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let archivo = raiz.appendingPathComponent("almacenamiento.json")
        var configuracion = ConfiguracionAlmacenamiento()
        configuracion.troncal = AsignacionVolumen(uuid: "u", nombre: "Uno", ruta: "/Volumes/Uno")
        try configuracion.codificar().write(to: archivo)
        let primera = NombreAlmacenamiento.FirmaArchivo.de(archivo)
        configuracion.troncal = AsignacionVolumen(uuid: "u", nombre: "Otro nombre más largo", ruta: "/Volumes/Uno")
        try configuracion.codificar().write(to: archivo)
        #expect(primera != NombreAlmacenamiento.FirmaArchivo.de(archivo))
    }

    @Test("Las claves del restablecimiento son fijas; solo el rótulo visible lleva el nombre")
    func restablecimientoFijo() {
        #expect(RestablecimientoBrida.claves == RestablecimientoBrida.grupos.flatMap(\.claves))
        #expect(RestablecimientoBrida.prefijos.contains("b4."))
        let rotulos = RestablecimientoBrida.grupos.flatMap(\.ajustes)
        #expect(!rotulos.contains(RestablecimientoBrida.ajusteFiltrosAlmacenamiento))
        #expect(rotulos.contains("Barra de filtros \(NombreAlmacenamiento.actual.de)"))
    }

    @Test("La matriz es fija y la sección se llama Almacenamiento, sea cual sea el disco")
    func matrizFija() throws {
        let celda = try #require(MatrizEstados.celda("almacenamiento"))
        #expect(celda.titulo == "Almacenamiento")
        #expect(MatrizEstados.todas.count == Set(MatrizEstados.todas.map(\.id)).count)
    }
}
