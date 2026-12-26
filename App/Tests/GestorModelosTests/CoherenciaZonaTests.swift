//
//  CoherenciaZonaTests.swift — regresiones de la coherencia visual
//
//  Zona Galería / Inicio / Inventario. Las comprobaciones de fuente fijan los
//  patrones que producían etiquetas AX duplicadas y títulos repetidos; el resto
//  comprueba el texto y la lógica que ve la persona, sin llegar a pintar UI.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Galería, Inicio e Inventario", .estadoDePruebaPropio)
@MainActor
struct CoherenciaZonaTests {
    static var raiz: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
    }

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    private func fila(id: String, activo: Bool) -> FilaModelo {
        let modelo = ModeloSnapshot(
            idBackend: id, nombre: id, motor: "egemma", servidorPropio: true,
            activo: activo, trabajando: false, ramGib: nil, usuarios: [],
            contexto: nil, vision: false, opcionesContexto: [],
            razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: [], motorElegido: nil, tokS: nil)
        return FilaModelo(modelo: modelo, medicion: nil)
    }

    // MARK: Galería

    @Test("Las ocho pestañas tienen nombre propio y el contenedor ya no las tapa")
    func pestañasConNombre() throws {
        let nombres = PestanaGaleria.allCases.map(\.titulo)
        #expect(nombres.count == 8)
        #expect(Set(nombres).count == 8)
        #expect(nombres == [
            "Imágenes", "Vídeo", "Voz", "Música", "Ambientes", "Efectos de sonido", "3D", "Papelera",
        ])
        #expect(nombres.contains("Imágenes"))
        #expect(nombres.contains("Papelera"))

        let vista = try fuente("Galeria/VistaGaleria.swift")
        #expect(!vista.contains(".accessibilityLabel(\"Tipos de generación\")"))
        #expect(vista.contains(".accessibilityLabel(pestana.titulo)"))
        // El armazón dibuja el único título de sección.
        #expect(!vista.contains("Text(\"Galería\").font(Estilo.tituloVista)"))
    }

    @Test("Filtros de fecha en español y sin filtros en una pestaña vacía")
    func filtrosLegibles() throws {
        #expect(TextosGaleria.desdeSinLimite == "Desde el principio")
        #expect(TextosGaleria.hastaSinLimite == "Sin límite")
        let vista = try fuente("Galeria/VistaGaleria.swift")
        #expect(!vista.contains("Sin desde"))
        #expect(!vista.contains("Sin hasta"))
        #expect(vista.contains("if barraVisible {"))
    }

    @Test("Sin modelo el título dice «Generación sin modelo» y el tipo va aparte")
    func tituloDeReserva() {
        #expect(TextosGaleria.titulo(modeloId: nil, tipo: "3d") == "Generación sin modelo")
        #expect(TextosGaleria.titulo(modeloId: " Equipo/Modelo-X ".trimmingCharacters(in: .whitespaces),
                                         tipo: "imagen") == "Modelo X")
        #expect(TextosGaleria.subtituloTipo("3d") == "3D")
        #expect(TextosGaleria.subtituloTipo("audio_voz") == "Voz")
    }

    @Test("Catorce tarjetas producen catorce nombres AX distintos por acción")
    func controlesDeTarjetaNombranSuElemento() {
        let titulos = (0..<14).map { "Modelo-\($0)" }
        let seleccion = titulos.map { TextosGaleria.etiquetaSeleccion(titulo: $0, seleccionada: false) }
        let favoritos = titulos.map { TextosGaleria.etiquetaFavorito(titulo: $0, favorita: false) }
        #expect(Set(seleccion).count == 14)
        #expect(Set(favoritos).count == 14)
        #expect(seleccion[0] == "Añadir a la selección: Modelo-0")
        #expect(favoritos[13] == "Añadir a favoritos: Modelo-13")
        #expect(TextosGaleria.etiquetaSeleccion(titulo: "Modelo-0", seleccionada: true)
                == "Quitar de la selección: Modelo-0")
        // Dos generaciones del mismo modelo se distinguen por su fecha.
        let a = TextosGaleria.etiquetaFavorito(titulo: "Modelo-0", detalle: "27/11/26 14:12", favorita: false)
        let b = TextosGaleria.etiquetaFavorito(titulo: "Modelo-0", detalle: "27/11/26 13:52", favorita: false)
        #expect(a != b)
        #expect(a == "Añadir a favoritos: Modelo-0, 27/11/26 14:12")
        #expect(TextosGaleria.etiquetaSeleccion(titulo: "Modelo-0", detalle: "27/11/26 13:52",
                                                    referencia: "ab12cd", seleccionada: false)
                != TextosGaleria.etiquetaSeleccion(titulo: "Modelo-0", detalle: "27/11/26 13:52",
                                                       referencia: "ef34gh", seleccionada: false))
    }

    // MARK: Inicio

    @Test("La contradicción de carga se resuelve separando generación y servicios")
    func estadoDeCargaPorFuente() {
        let filas = [fila(id: "embeddinggemma-2", activo: true), fila(id: "inkling-2-mini", activo: false)]
        let texto = DatosPanel.resumenCarga(filas: filas, idsModelosB28: Set(["inkling-2-mini"]))
        #expect(texto.contains("2 modelos en el inventario"))
        #expect(texto.contains("1 servicio activo (inventario)"))
        #expect(!texto.contains("1 cargado"))

        let sinB28 = DatosPanel.resumenCarga(filas: filas, idsModelosB28: nil)
        #expect(sinB28.contains("1 activo (inventario)"))
        #expect(DatosPanel.resumenCarga(filas: [], idsModelosB28: []).contains("ninguno activo"))
    }

    @Test("El panel de capacidad rotula su alcance sin códigos internos")
    func alcanceCapacidad() throws {
        let panel = try fuente("Visual/VistaCapacidad.swift")
        #expect(panel.contains("TextosZona02d.t(\"capacidad.modelos-de-generacion-cargados\")"))
        #expect(panel.contains("TextosZona02d.t(\"capacidad.ningun-modelo-de-generacion-aparece-cargado\")"))
        #expect(TextosZona02d.t("capacidad.modelos-de-generacion-cargados", locale: Locale(identifier: "es"))
                == "Modelos de generación cargados")
        #expect(TextosZona02d.t("capacidad.ningun-modelo-de-generacion-aparece-cargado", locale: Locale(identifier: "es"))
                == "Ahora mismo no hay ningún modelo de generación cargado.")
        #expect(!panel.contains("(capacidad)"))
        #expect(!panel.contains("lectura capacidad"))
    }

    @Test("Inicio va de lo importante a lo técnico, y lo técnico nace plegado")
    func ordenDeInicio() throws {
        let inicio = try fuente("Visual/InicioGaleria.swift")
        let cuerpo = try #require(inicio.components(separatedBy: "var body: some View {").dropFirst().first)
        let sitios = try ["protagonista", "ahora }", "tuMac", "retomar", "ContratoUX.masDetalles"].map {
            try #require(cuerpo.range(of: $0), "\($0)").lowerBound
        }
        #expect(sitios == sitios.sorted())
        #expect(inicio.contains("@AppStorage(\"b4.inicio.detalle\") private var conDetalle = false"))
        // La tabla de modelos y el catálogo duplicaban la barra lateral.
        #expect(!inicio.contains("TablaBrida("))
    }

    @Test("Inicio no dice que no hay modelos mientras todavía se están leyendo")
    func inicioNoAdelantaSinModelos() throws {
        let inicio = try fuente("Visual/InicioGaleria.swift")
        #expect(!inicio.contains("case .leidos, .leyendo:"))
        let desde = try #require(inicio.range(of: "case .leyendo:"))
        let rama = inicio[desde.upperBound...].prefix { $0 != "\n" }
        #expect(!rama.contains("sinModelos"))
        #expect(inicio.contains("case .leidos: if let elegirPrimerModelo { sinModelos(elegirPrimerModelo) }"))
    }

    @Test("La tabla del Inventario conserva acción, estado y memoria en 1100, 1440 y 1920")
    func columnasInventario() {
        // 1100 con inspector abierto: el contenido queda por debajo de 620.
        #expect(ColumnasInventarioVista.apiladas(ancho: 492))
        #expect(!ColumnasInventarioVista.muestraTipo(ancho: 492))
        #expect(!ColumnasInventarioVista.muestraMotor(ancho: 492))
        // 1440 y 1920 con inspector abierto: tabla de una línea, con el motor; el tipo, si además cabe la memoria.
        for ancho in [832.0, 1_312.0] {
            #expect(!ColumnasInventarioVista.apiladas(ancho: ancho))
            #expect(ColumnasInventarioVista.muestraMotor(ancho: ancho))
        }
        #expect(!ColumnasInventarioVista.muestraTipo(ancho: 832))
        #expect(ColumnasInventarioVista.muestraTipo(ancho: 1_312))
        #expect(ColumnasInventarioVista.anchoAccion == 104)
    }

    // MARK: Inventario

    @Test("El panel `modelos-servicios` nace plegado con un resumen que cuadra")
    func serviciosPlegados() throws {
        #expect(PanelServiciosInventario.resumen(cantidad: 0, activos: 0) == "0 modelos que usan otros programas · ninguno encendido")
        #expect(PanelServiciosInventario.resumen(cantidad: 18, activos: 1)
                == "18 modelos que usan otros programas · 1 encendido")
        let vista = try fuente("VistaServicios.swift")
        #expect(vista.contains("DesplegableBrida(tituloPlegable"))
        let inventario = try fuente("VistaInventario.swift")
        let tabla = try #require(inventario.range(of: "case .lista: tabla"))
        let panel = try #require(inventario.range(of: "PanelServiciosInventario(modo: modo)"))
        #expect(tabla.lowerBound < panel.lowerBound)
    }

    @Test("El desenlace se muestra arriba y el estado de Parar sale del estado resuelto")
    func resultadoVisibleYEstado() throws {
        let inventario = try fuente("VistaInventario.swift")
        #expect(inventario.contains(".destinoDesplazamiento(\"resultado-accion\")"))
        #expect(inventario.contains("ancla = AnclaDesplazamiento(id: \"resultado-accion\""))
        let acciones = try fuente("AccionesModeloVista.swift")
        #expect(acciones.contains("private var cargado: Bool { almacen.estadoDeCarga(modelo).estaCargado }"))
        #expect(!acciones.contains("estaCargado || modelo.activo"))

        let fallido = EstadoCargaModelo(activo: true,
            carga: EstadoCargaDTO(id: "x", jobId: "j", accion: "cargar", estado: "fallido",
                                  paso: nil, mensaje: "firma rechazada", contexto: nil,
                                  progreso: nil, actualizado: 1))
        #expect(!fallido.estaCargado)
        #expect(fallido.etiqueta == "Error")
    }
}
