//
//  TablaMotoresTests.swift — la tabla de Motores, legible
//
//  Defecto #3 de la preauditoría: estado con su palabra, modalidad legible en la
//  columna, nombres sin truncar a 1440 pt, «8 de 34 instalados» y unidades con
//  su dominio. Todo lo que se prueba aquí es la decisión pura que pinta la
//  tabla; ningún caso lanza el backend ni abre una ventana.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Tabla de Motores legible", .estadoCompartidoEnSerie)
struct TablaMotoresTests {

    private func motorCatalogo(_ json: String) throws -> MotorCatalogo {
        try JSONDecoder().decode(MotorCatalogo.self, from: Data(json.utf8))
    }

    private func fila(id: String = "llamacpp", estado: String, versionInstalada: String? = nil,
                      versionDisponible: String? = nil, tipo: String? = "motor",
                      modalidades: [String]? = nil, actualizacionPendiente: Bool? = nil,
                      externo: Bool? = nil) throws -> FilaMotor {
        let version = versionInstalada.map { "\"\($0)\"" } ?? "null"
        let disponible = versionDisponible.map { "\"\($0)\"" } ?? "null"
        let tipoJSON = tipo.map { "\"\($0)\"" } ?? "null"
        let modalidadesJSON = modalidades.map { lista in
            "[" + lista.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        } ?? "null"
        let pendiente = actualizacionPendiente.map(String.init) ?? "null"
        let esExterno = externo.map(String.init) ?? "null"
        return FilaMotor(try motorCatalogo("""
        {"id":"\(id)","version_instalada":\(version),"version_disponible":\(disponible),
         "origen_oficial":null,"sha256":null,"estado":"\(estado)","salud":null,
         "modelos_compatibles":[],"tipo":\(tipoJSON),"modalidades":\(modalidadesJSON),
         "actualizacion_pendiente":\(pendiente),"externo":\(esExterno)}
        """))
    }

    // MARK: Estado: siempre con su palabra

    @Test("Cada situación lleva su palabra junto al icono, y nada de lo que anota el actualizador llega a la tabla")
    func estadoSiempreConTexto() throws {
        let casos: [(FilaMotor, String, TonoEstadoMotor, IconoBrida)] = [
            (try fila(estado: "reprobada y desvetada 0.40.25", versionInstalada: "0.40.25"), "Instalado", .activo, .aplicado),
            (try fila(estado: "v0.47.0: la prueba no pasó (240 s)", versionInstalada: "v0.46.0"), "Instalado", .activo, .aplicado),
            (try fila(estado: "no instalado"), "No instalado", .neutro, .vacio),
            (try fila(estado: "sin acceso al feed"), "No instalado", .neutro, .vacio),
            (try fila(estado: "b13046 → b13047 (la anterior queda de respaldo)", versionInstalada: "b13047",
                      versionDisponible: "b13049", actualizacionPendiente: true), "Hay actualización", .trabajando, .desactualizado),
            (try fila(estado: "b13047 → b13051 (la anterior queda de respaldo)", versionInstalada: "b13051",
                      versionDisponible: "b13051"), "Instalado", .activo, .aplicado),
            (try fila(estado: "apagado", externo: true), "Instalado", .activo, .aplicado),
        ]
        for (fila, texto, tono, icono) in casos {
            let presentacion = fila.presentacionEstado()
            #expect(presentacion.texto == texto)
            #expect(presentacion.tono == tono)
            #expect(presentacion.icono == icono)
        }
    }

    @Test("Un programa aparte sale en la lista, pero no se cuenta como motor de Brida")
    func elExternoNoSeCuenta() throws {
        let filas = [try fila(estado: "instalado", versionInstalada: "1"), try fila(id: "lmstudio", estado: "apagado", externo: true)]
        #expect(ListaMotores.motoresDeBrida(filas) == 1)
        #expect(ListaMotores.instalados(filas) == 1)
    }

    @Test("El catálogo abierto de captura solo se interpreta con --seccion")
    func catalogoAbiertoDeCaptura() {
        #expect(ArgumentosCaptura.catalogoMotoresAbierto(
            en: ["--seccion=motores", "--catalogo-motores=abierto"]))
        #expect(!ArgumentosCaptura.catalogoMotoresAbierto(en: ["--catalogo-motores=abierto"]))
        #expect(!ArgumentosCaptura.catalogoMotoresAbierto(
            en: ["--seccion=motores", "--catalogo-motores=cerrado"]))
        #expect(!ArgumentosCaptura.catalogoMotoresAbierto(en: ["--seccion=motores"]))
    }

    @Test("El filtro de modalidad de captura solo se interpreta con --seccion")
    func filtroModalidadDeCaptura() {
        #expect(ArgumentosCaptura.filtroModalidad(
            en: ["--seccion=motores", "--filtro-modalidad=otro"]) == .otro)
        #expect(ArgumentosCaptura.filtroModalidad(en: ["--filtro-modalidad=otro"]) == nil)
        #expect(ArgumentosCaptura.filtroModalidad(
            en: ["--seccion=motores", "--filtro-modalidad=inventada"]) == nil)
        #expect(ArgumentosCaptura.filtroModalidad(en: ["--seccion=motores"]) == nil)
    }

    // MARK: Modalidad legible

    @Test("La columna nombra la modalidad declarada, no un icono sin etiqueta")
    func modalidadLegible() throws {
        let conUna = try fila(estado: "instalado", modalidades: ["audio_voz"])
        #expect(conUna.modalidadPrincipal == "audio_voz")
        #expect(PresentacionModalidad.titulo(conUna.modalidadPrincipal) == "Audio/voz")

        let varias = try fila(estado: "instalado", modalidades: ["imagen", "musica", "video"])
        #expect(varias.modalidadPrincipal == "imagen")
        // El orden es el fijo de la taxonomía, no el de llegada del backend.
        #expect(varias.etiquetasModalidad == ["Imagen", "Vídeo", "Música"])
    }

    @Test("Sin modalidades declaradas no se deduce ninguna del nombre")
    func sinModalidad() throws {
        let sinDato = try fila(estado: "no instalado", modalidades: nil)
        #expect(sinDato.modalidadPrincipal == nil)
        #expect(sinDato.etiquetasModalidad.isEmpty)
    }

    @Test("Una clave futura fuera de la taxonomía se conserva legible")
    func modalidadFutura() throws {
        let futura = try fila(estado: "instalado", modalidades: ["voz_cantada"])
        #expect(futura.modalidadPrincipal == "voz_cantada")
        #expect(PresentacionModalidad.titulo(futura.modalidadPrincipal) == "Voz cantada")
    }

    // MARK: Recuento con palabra

    @Test("El recuento dice «8 de 34 instalados», con singular para uno")
    func resumenConPalabra() {
        #expect(ListaMotores.resumenInstalados(instalados: 8, total: 34) == "8 de 34 instalados")
        #expect(ListaMotores.resumenInstalados(instalados: 1, total: 34) == "1 de 34 instalado")
        #expect(ListaMotores.resumenInstalados(instalados: 0, total: 0) == "0 de 0 instalados")
    }

    @Test("Instalado es quien lo declara o quien tiene versión; el filtro no lo cambia")
    func instaladosDelCatalogo() throws {
        let instalado = try fila(id: "a", estado: "instalado", versionInstalada: "1.0")
        let conVersion = try fila(id: "b", estado: "actualizado de 0.1 a 0.2", versionInstalada: "0.2")
        let ausente = try fila(id: "c", estado: "no instalado")
        #expect(ListaMotores.instalados([instalado, conVersion, ausente]) == 2)
        #expect(ListaMotores.instalados([]) == 0)
    }

    // MARK: Medida histórica

    @Test("Una medida de un motor ausente se marca histórica; la de un instalado, no")
    func medidaHistorica() throws {
        let motores = try Fixture.decodificar(RespuestaMotores.self, "modelos_servicios_motores")
        let series = try JSONDecoder().decode(
            RespuestaBenchmarkMultimedia.self,
            from: Data(#"""
            {"version_contrato":1,"capturado":"2026-11-25 05:16:00","series":[
              {"clave_comparacion":"sha256:video-a","modalidad":"video",
               "condiciones":{"motor":"fastvideo","modelo":"wan22"},
               "metrica":"segundos_por_segundo_de_video","unidad":"s/s","mejor":"menor",
               "n":4,"n_con_dato":4,"mediana":154.19,"minimo":150.0,"maximo":160.0,
               "ultima":"2026-11-25 05:12:00","medidas":["video"]}
            ],"error":null}
            """#.utf8))
        let filas = MotorDatos.filas(motores, benchmarkMultimedia: series)
        let ausente = try #require(filas.first { $0.id == "fastvideo" })
        #expect(ausente.situacion == .noInstalado)
        #expect(ausente.mejorMedida != nil)
        #expect(ausente.medidaEsHistorica)
        #expect(ausente.mejorMedida?.cifra == FormatoNumeros.segundos(154.19) && ausente.mejorMedida?.pie == "por segundo de vídeo")
        #expect(ausente.mejorMedida?.etiquetaAccesible(historica: true).hasSuffix("cuando estaba instalado") == true)

        let sinMedida = try #require(filas.first { $0.id == "sd-cpp" })
        #expect(sinMedida.mejorMedida == nil)
        #expect(!sinMedida.medidaEsHistorica)
    }

    // MARK: Anchura y columnas

    /// Ancho real del nombre con la misma tipografía que la fila (OpenTUI Mono 12).
    private func ancho(_ texto: String) -> CGFloat {
        _ = FuentesBrida.registrar()
        let fuente = NSFont(name: Estilo.Familia.mono.rawValue, size: 12)
            ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        return (texto as NSString).size(withAttributes: [.font: fuente]).width
    }

    @Test("A 1440 pt la tabla tiene Motor, Modalidad, Estado, Versión y Medida, y caben todas")
    func columnasA1440() {
        // A 1440 pt de ventana, dentro de la sección la tabla mide unos 1111 pt.
        let anchoTabla: CGFloat = 1111
        let columnas = ListaMotores.columnasMotores(ancho: anchoTabla)
        let claves = columnas.map(\.clave)
        #expect(claves == [.motor, .modalidad, .estado, .version, .medida],
                "a 1440 pt faltan columnas: \(claves)")
        let minimo = GeometriaTablaBrida.anchoMinimo(columnas.map(\.ancho), espacio: Estilo.espacioGrupo)
        #expect(minimo <= anchoTabla,
                "las columnas piden \(minimo) pt y la tabla solo tiene \(anchoTabla) pt")
    }

    @Test("En columna estrecha se retiran Modalidad y Versión, pero nunca el nombre del motor")
    func columnasEstrechas() {
        let estrechas = ListaMotores.columnasMotores(ancho: 900).map(\.clave)
        #expect(estrechas.contains(.motor))
        #expect(!estrechas.contains(.modalidad))
        #expect(!estrechas.contains(.version))
    }

    @Test("La columna Motor cabe los nombres reales y no los trunca")
    func anchoMotorSuficiente() {
        let disponibles = ListaMotores.anchoColumnaMotor - ListaMotores.aireColumnaMotor
        let nombres = ["llama.cpp (PrismML)", "LM Studio (interno)", "stable-diffusion.cpp",
                       "ACE-Step", "EmbeddingGemma", "Magenta RealTime", "llama.cpp"]
        for nombre in nombres {
            let medido = ancho(nombre)
            #expect(medido > 0)
            #expect(medido <= disponibles,
                    "«\(nombre)» mide \(medido) pt y solo dispone de \(disponibles) pt")
        }
    }

    @Test("La columna Medida cabe la cifra más larga")
    func anchoMedidaSuficiente() {
        // Icono (12) + separación (4) + cifra en mono 12.
        let aire: CGFloat = 12 + Estilo.espacioMicro
        let cifra = "12 min y 34 s"
        #expect(aire + ancho(cifra) <= ListaMotores.anchoColumnaMedida,
                "«\(cifra)» no cabe en \(ListaMotores.anchoColumnaMedida) pt")
    }

    // MARK: Esqueleto de carga con la geometría de la tabla

    /// Texto de un archivo de la app, como hacen las pruebas de adaptación.
    private func fuente(_ nombre: String, subcarpeta: String = "") throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(subcarpeta)
            .appendingPathComponent(nombre), encoding: .utf8)
    }

    @Test("El esqueleto de carga toma las columnas de la tabla: no hay lista paralela")
    func esqueletoUsaColumnasDeLaTabla() {
        for ancho in [760, 900, 1000, 1111, 1200, 1440] as [CGFloat] {
            let tabla = ListaMotores.columnasMotores(ancho: ancho)
            let esqueleto = ListaMotores.columnasEsqueletoCarga(ancho: ancho)
            #expect(esqueleto.map(\.clave) == tabla.map { "\($0.clave)" },
                    "a \(ancho) pt las claves no son las de la tabla")
            #expect(esqueleto.map(\.titulo) == tabla.map(\.titulo))
            #expect(esqueleto.map(\.ancho) == tabla.map(\.ancho),
                    "a \(ancho) pt los anchos no son los de la tabla")
            #expect(esqueleto.map(\.alineacion) == tabla.map(\.alineacion))
        }
    }

    @Test("A 900 pt el esqueleto enseña Motor, Estado y Medida; a 1440, las cinco columnas")
    func esqueletoColumnasPorAncho() {
        #expect(ListaMotores.columnasEsqueletoCarga(ancho: 900).map(\.titulo)
                == ["Motor", "Estado", "Medida"])
        #expect(ListaMotores.columnasEsqueletoCarga(ancho: 1440).map(\.titulo)
                == ["Motor", "Modalidad", "Estado", "Versión", "Medida"])
    }

    @Test("El esqueleto hereda el ancho fijo de cada columna y la medida a la derecha")
    func esqueletoAnchosYAlineacion() {
        let estrecho = ListaMotores.columnasEsqueletoCarga(ancho: 900)
        #expect(estrecho.map(\.ancho) == [.fijo(ListaMotores.anchoColumnaMotor),
                                          .fijo(ListaMotores.anchoColumnaEstado),
                                          .flexible(minimo: ListaMotores.anchoColumnaMedida)])
        #expect(estrecho.map(\.alineacion) == [.inicio, .inicio, .fin])

        let amplio = ListaMotores.columnasEsqueletoCarga(ancho: 1440)
        #expect(amplio.map(\.ancho) == [.fijo(ListaMotores.anchoColumnaMotor),
                                        .fijo(ListaMotores.anchoColumnaModalidad),
                                        .fijo(ListaMotores.anchoColumnaEstado),
                                        .flexible(minimo: 80),
                                        .fijo(ListaMotores.anchoColumnaMedida)])
        #expect(amplio.map(\.alineacion) == [.inicio, .inicio, .inicio, .inicio, .fin])
    }

    @Test("La carga de Motores pide el esqueleto de tabla con las columnas de la tabla")
    func cargaPideColumnas() throws {
        let vista = try fuente("VistaMotores.swift")
        #expect(vista.contains("forma: .tablaColumnas"))
        #expect(vista.contains("columnas: ListaMotores.columnasEsqueletoCarga"))
        // Las filas del esqueleto pasan por el mismo componente que las cargadas.
        let esqueleto = try fuente("EsqueletosBrida.swift", subcarpeta: "Visual")
        #expect(esqueleto.contains("FilaTablaBrida(tabla: \"esqueleto\", columnas: especificacion"))
    }

}
