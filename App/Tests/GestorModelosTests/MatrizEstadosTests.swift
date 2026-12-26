//
//  MatrizEstadosTests.swift — sección × estado sin lanzar la app
//
//  Recorre el inventario de celdas y comprueba, para cada una, que los cuatro
//  estados tienen argumento de captura, fase traducida, ilustración pixel con
//  texto y acción, y diagnóstico redactado. Solo inspecciona modelos, vistas y
//  argumentos: ni red, ni backend, ni ventana, ni portapapeles.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Matriz sección × estado", .serialized, .estadoDePruebaPropio)
@MainActor
struct MatrizEstadosTests {

    private var celdas: [CeldaMatriz] { MatrizEstados.todas }

    @Test("El inventario cubre las secciones, el Estudio y la Galería")
    func cobertura() {
        #expect(MatrizEstados.secciones.count == 21)
        #expect(MatrizEstados.secciones.map(\.id) == Seccion.todas.map(\.id))
        #expect(MatrizEstados.pestanasEstudio.count == ModalidadEstudio.allCases.count)
        #expect(MatrizEstados.pestanasEstudio.map(\.id) == ModalidadEstudio.allCases.map { "estudio-\($0.rawValue)" })
        #expect(MatrizEstados.pestanasGaleria.count == PestanaGaleria.allCases.count)
        #expect(MatrizEstados.pestanasGaleria.map(\.id) ==
                PestanaGaleria.allCases.map { "galeria-\($0.rawValue)" })
        #expect(Set(celdas.map(\.id)).count == celdas.count)
        #expect(celdas.filter(\.implementada).count
                == Seccion.todas.count + ModalidadEstudio.allCases.count + PestanaGaleria.allCases.count)
    }

    @Test("Cada celda tiene icono pixel propio y una acción útil o una consulta directa")
    func componentesDelVacio() {
        for celda in celdas {
            #expect(!celda.titulo.isEmpty, "sin título: \(celda.id)")
            #expect(!celda.textoVacio.isEmpty, "sin texto: \(celda.id)")
            if celda.tipo == .seccion {
                #expect(celda.tituloVacio == Seccion.todasPorId[celda.seccionId]?.vacioTitulo,
                        "el título vacío no coincide con Seccion: \(celda.id)")
                #expect(celda.textoVacio.split(separator: " ").count <= 9,
                        "el mensaje vacío es demasiado largo: \(celda.id)")
            }
            if TextosVacioSeccion.paraSeccion(celda.seccionId)?.sinAccion == true {
                #expect(celda.accionVacia.isEmpty, "la consulta semántica usa el campo como acción: \(celda.id)")
                #expect(AccionVacioSeccion.paraCelda(celda)?.rotulo == "Abrir Inventario",
                        "el placeholder forzado debe ofrecer una salida: \(celda.id)")
            } else {
                #expect(!celda.accionVacia.isEmpty, "sin acción: \(celda.id)")
                #expect(AccionVacioSeccion.paraCelda(celda) != nil, "sin destino: \(celda.id)")
            }
            #expect(!celda.causaError.isEmpty, "sin causa: \(celda.id)")
            let raster = IconoRaster.url(para: celda.icono)
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap { IconoRaster.rasterizar(datos: $0, lado: 24) }
            #expect(raster != nil, "sin SVG pixel: \(celda.id) (\(celda.icono.archivo))")
        }
        let iconos = MatrizEstados.secciones.map(\.icono)
        #expect(Set(iconos).count == iconos.count)
        // La ilustración forzada usa el mismo catálogo que el estado vacío real.
        for celda in celdas {
            let vista = VistaEstado(celda: celda, estado: .vacio)
            let campos = Dictionary(uniqueKeysWithValues: Mirror(reflecting: vista).children.compactMap {
                child -> (String, Any)? in
                guard let etiqueta = child.label else { return nil }
                return (etiqueta, child.value)
            })
            #expect(campos["celda"] as? CeldaMatriz == celda)
            #expect(campos["estado"] as? EstadoMatriz == .vacio)
        }
    }

    @Test("La matriz round-trip: cada celda y estado vuelve del argumento de captura")
    func argumentosPorCeldaYEstado() {
        for celda in celdas {
            for estado in EstadoMatriz.allCases {
                let argumentos = ArgumentosMatriz.argumentos(para: celda, estado: estado)
                #expect(argumentos.contains("--seccion=\(celda.seccionId)"))
                #expect(argumentos.contains("--estado=\(estado.rawValue)"))
                if celda.tipo == .pestanaEstudio, let seleccion = celda.seleccion {
                    #expect(argumentos.contains("--estudio=\(seleccion)"))
                }
                if celda.tipo == .pestanaGaleria, let seleccion = celda.seleccion {
                    #expect(argumentos.contains("--galeria=\(seleccion)"))
                }
                #expect(ArgumentosMatriz.estado(for: celda, en: argumentos) == estado,
                        "no se leyó \(estado.rawValue) en \(celda.id)")
                #expect(ArgumentosCaptura.hayDatosDemostracion(en: argumentos))
            }
        }
    }

    @Test("La fase forzada no depende de lo que haya leído el almacén")
    func fasesForzadas() {
        for celda in celdas {
            for (estado, esperada) in [
                (EstadoMatriz.normal, FaseSeccion.listo),
                (.cargando, .cargando),
                (.vacio, .vacio),
                (.error, .error(celda.causaError)),
                (.obsoleto, .obsoleto),
            ] {
                let argumentos = ArgumentosMatriz.argumentos(para: celda, estado: estado)
                #expect(ArgumentosMatriz.fase(real: .listo, celda: celda, en: argumentos) == esperada,
                        "fase de \(celda.id)/\(estado.rawValue)")
            }
            // Sin argumentos, la fase real queda intacta.
            #expect(ArgumentosMatriz.fase(real: .error("real"), celda: celda, en: []) == .error("real"))
        }
    }

    @Test("La semilla explícita funciona también sin --seccion")
    func semillaExplicit() {
        for celda in celdas {
            for estado in EstadoMatriz.allCases {
                let argumentos = ["--semilla=\(celda.id):\(estado.rawValue.uppercased())"]
                #expect(ArgumentosMatriz.estado(for: celda, en: argumentos) == estado)
            }
        }
        #expect(ArgumentosMatriz.estado(for: celdas[0], en: ["--semilla=otra:vacio"]) == nil)
        #expect(ArgumentosMatriz.estado(for: celdas[0], en: ["--semilla=\(celdas[0].id):mal"]) == nil)
    }

    @Test("El error forzado pasa por ErrorLegible y el diagnóstico redacta rutas y claves")
    func errorLegible() {
        for celda in celdas {
            let argumentos = ArgumentosMatriz.argumentos(para: celda, estado: .error)
            guard case let .error(causa) = ArgumentosMatriz.fase(
                real: .listo, celda: celda, en: argumentos) else {
                Issue.record("sin error en \(celda.id)")
                continue
            }
            let presentacion = ErrorLegible.presentar(texto: causa)
            #expect(!presentacion.causa.isEmpty)
            #expect(presentacion.causa == celda.causaError)
            let texto = DiagnosticoBrida.texto(
                titulo: celda.titulo, causa: presentacion.causa,
                detalle: EstadoSinDatos.detalleDiagnostico(causa: causa, detalle: nil),
                seccion: celda.titulo, condicion: nil,
                usuario: "ana", carpetaPersonal: "/Users/ana")
            #expect(texto.contains("Brida · diagnóstico"))
            #expect(!texto.contains("/Users/"))
            #expect(!texto.contains("ana"))
        }
    }

    @Test("El esqueleto forzado conserva la geometría de la sección")
    func geometriaDelEsqueleto() {
        for celda in MatrizEstados.secciones {
            let directo = FormaEsqueleto.deSeccion(celda.id)
            #expect(directo == celda.forma, "forma de \(celda.id)")
        }
        #expect(MatrizEstados.celda("inventario")?.forma == .inventario)
        #expect(MatrizEstados.celda("recomendados")?.forma == .recomendadosRejilla)
        #expect(MatrizEstados.celda("estudio-imagen")?.forma == .formulario)
        #expect(MatrizEstados.celda("galeria-imagen")?.forma == .galeriaRejilla)
        // Ninguna sección principal cae en el párrafo genérico.
        #expect(MatrizEstados.secciones.allSatisfy { $0.forma != .lineas })
        // La rejilla o la lista elegida cambia solo la silueta de esas dos celdas.
        let inventario = MatrizEstados.celda("inventario")!
        let recomendados = MatrizEstados.celda("recomendados")!
        let actividad = MatrizEstados.celda("actividad")!
        #expect(FormaEsqueleto.deCeldaS76(inventario) == .inventario)
        #expect(FormaEsqueleto.deCeldaS76(inventario, modoInventario: .rejilla) == .inventarioRejilla)
        #expect(FormaEsqueleto.deCeldaS76(recomendados) == .recomendadosRejilla)
        #expect(FormaEsqueleto.deCeldaS76(recomendados, modoRecomendados: .lista) == .recomendados)
        #expect(FormaEsqueleto.deCeldaS76(actividad, modoInventario: .lista) == .listaFilas)
    }

    @Test("La matriz cubre cada celda en cuatro estados forzables y tres anchos")
    func anchosDeLaPuerta() {
        #expect(AnchoMatriz.allCases.map(\.rawValue) == [900, 1200, 1440])
        #expect(ArgumentosMatriz.totalReferencias()
                == MatrizEstados.todas.count * EstadoMatriz.allCases.count * 3)
        for celda in celdas {
            for estado in EstadoMatriz.allCases {
                for ancho in AnchoMatriz.allCases {
                    let id = ArgumentosMatriz.identificadorReferencia(
                        celda: celda, estado: estado, ancho: ancho)
                    #expect(id == "\(celda.id)-\(ancho.rawValue)-\(estado.rawValue)")
                }
            }
        }
    }

    @Test("Cada pestaña del Estudio usa el escenario que siembra su modalidad")
    func escenariosEstudio() throws {
        let esperado: [ModalidadEstudio: String] = [
            .imagen: "txt2img", .video: "video", .voz: "voz",
            .musica: "musica", .sfx: "sfx", .audio: "audio", .texto: "texto", .tresD: "3d",
        ]
        for celda in MatrizEstados.pestanasEstudio {
            let raw = String(celda.id.dropFirst("estudio-".count))
            let modalidad = try #require(ModalidadEstudio(rawValue: raw))
            let escenario = try #require(esperado[modalidad])
            #expect(celda.seleccion == escenario, "escenario de \(modalidad.titulo)")
            #expect(celda.semilla == "--estudio=\(escenario)")
        }
    }

    private static let textoCarga = [
        "inventario": "el inventario",
        "recomendados": "las recomendaciones",
    ]
}
