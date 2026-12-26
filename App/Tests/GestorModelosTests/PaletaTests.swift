//
//  PaletaTests — grupos, paleta ⌘K y «Enviar a…»
//
//  Comprueba las reglas puras: los grupos cubren las 21 secciones una sola vez
//  sin renumerar, la paleta busca secciones, modelos, generaciones y acciones
//  reutilizando los catálogos existentes, y cada entidad solo ofrece destinos
//  que puede abrir de verdad.
//

import AppKit
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Paleta y envíos", .estadoDePruebaPropio)
struct PaletaTests {
    // MARK: - Grupos de la barra lateral

    @Test("Los seis grupos cubren las 21 secciones una sola vez")
    func gruposCubrenTodas() {
        let grupos = Seccion.gruposEnOrden
        #expect(grupos.map(\.grupo) == [.inicio, .crear, .modelos, .sistema, .cuenta, .buscar])
        let filas = grupos.flatMap(\.secciones)
        #expect(filas.count == Seccion.todas.count)
        #expect(Set(filas.map(\.id)) == Set(Seccion.todas.map(\.id)))
        #expect(filas.count == Set(filas.map(\.id)).count)
    }

    @Test("Agrupar no renumera ni cambia los atajos")
    func numerosIntactos() {
        #expect(Seccion.todasPorId["inicio"]?.numero == 1)
        #expect(Seccion.todasPorId["estudio"]?.numero == 4)
        #expect(Seccion.todasPorId["proyectos"]?.numero == 21)
        let estudio = Seccion.todasPorId["estudio"]
        #expect(estudio?.grupo == .crear)
        #expect(estudio?.etiquetaNumero == "[04]")
        #expect(Seccion.todasPorId["inventario"]?.grupo == .modelos)
        #expect(Seccion.todasPorId["semantica"]?.grupo == .buscar)
    }

    // MARK: - Paleta

    @Test("Con la caja vacía se ofrece adónde ir: lo reciente, las secciones y los modelos; los temas, al escribir")
    func paletaVacia() {
        let modelo = filaModelo("qwen3-8b", nombre: "Qwen 3 8B", motor: "mtplx", modalidades: ["texto"])
        let catalogo = CatalogoPaleta.entradas(modelos: [modelo])
        let filas = CatalogoPaleta.filtrar("", en: catalogo)
        #expect(filas.allSatisfy { $0.familia == .seccion || $0.familia == .modelo })
        let grupos = CatalogoPaleta.grupos(filas, recientes: ["seccion:galeria", "borrado", "modelo:\(modelo.id)"],
                                           hayConsulta: false)
        #expect(grupos.first?.map(\.id) == ["seccion:galeria", "modelo:\(modelo.id)"])
        #expect(grupos.dropFirst().first?.first?.id == "seccion:inicio")
        let ids = grupos.flatMap(\.self).map(\.id)
        #expect(Set(ids).count == ids.count && ids.count == filas.count)
        #expect(CatalogoPaleta.filtrar("violeta", en: catalogo).first?.familia == .accion)
    }

    @Test("La primera fila que se ve es el mejor resultado, el que abre Retorno")
    func primeraFilaEsLaMejor() {
        let catalogo = CatalogoPaleta.entradas()
        for consulta in ["descargas", "violeta", "nav"] {
            let filtradas = CatalogoPaleta.filtrar(consulta, en: catalogo)
            let grupos = CatalogoPaleta.grupos(filtradas, recientes: ["seccion:galeria"], hayConsulta: true)
            #expect(grupos.first?.first == filtradas.first)
        }
    }

    @Test("Se recuerdan las últimas secciones y modelos abiertos, sin repetir y sin acciones")
    func recientes() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let catalogo = CatalogoPaleta.entradas()
        for id in ["seccion:inicio", "seccion:uso", "accion:navegacion", "seccion:inicio"] {
            RecientesPaleta.anotar(try #require(catalogo.first { $0.id == id }), en: defaults)
        }
        #expect(RecientesPaleta.leer(defaults) == ["seccion:inicio", "seccion:uso"])
    }

    @Test("La consulta busca secciones por nombre y por sinónimo")
    func buscaSeccion() throws {
        let filas = CatalogoPaleta.filtrar("descargas", en: CatalogoPaleta.entradas())
        let primera = try #require(filas.first)
        #expect(primera.familia == .seccion)
        #expect(primera.titulo == "Descargas")
        #expect(primera.destino == .seccion("descargas"))
    }

    @Test("Modelos y generaciones se encuentran por su contenido real")
    func buscaEntidades() throws {
        let modelo = filaModelo("qwen3-8b", nombre: "Qwen 3 8B", motor: "mtplx", modalidades: ["texto"])
        let generacion = elementoGaleria(jobId: "job-zorro", tipo: "imagen",
                                         prompt: "Un zorro con bufanda")
        let catalogo = CatalogoPaleta.entradas(modelos: [modelo], generaciones: [generacion])

        let porModelo = try #require(CatalogoPaleta.filtrar("qwen", en: catalogo).first)
        #expect(porModelo.familia == .modelo)
        #expect(porModelo.destino == .ficha(IdFichaUniversal(
            tipo: .modelo, referencia: modelo.id, titulo: "Qwen 3 8B")))

        let porPrompt = try #require(CatalogoPaleta.filtrar("zorro", en: catalogo).first)
        #expect(porPrompt.familia == .generacion)
        if case let .ficha(ficha) = porPrompt.destino {
            #expect(ficha.tipo == .generacion)
            #expect(ficha.referencia == "job-zorro")
        } else {
            Issue.record("La generación no abre su ficha 360")
        }
    }

    @Test("Dos generaciones sin prompt no comparten título en la paleta")
    func generacionesSinPromptDistintas() {
        let primera = ElementoGaleria(jobId: "g1", tipo: "imagen", estado: "Completada",
                                      fecha: "2026-11-30 10:15")
        let segunda = ElementoGaleria(jobId: "g2", tipo: "imagen", estado: "Completada",
                                      fecha: "2026-11-30 11:40")
        let catalogo = CatalogoPaleta.entradas(generaciones: [primera, segunda])
        let titulos = catalogo.filter { $0.familia == .generacion }.map(\.titulo)
        #expect(titulos.count == 2)
        #expect(Set(titulos).count == 2)
    }

    @Test("La ficha 360 abre el tipo correcto y una fila por identidad")
    func fichasSinDuplicados() {
        let modelo = filaModelo("m1", nombre: "Modelo uno", motor: nil, modalidades: ["texto"])
        let generacion = elementoGaleria(jobId: "g1", tipo: "imagen", prompt: "Escena")
        let catalogo = CatalogoPaleta.entradas(modelos: [modelo], generaciones: [generacion])
        let ids = catalogo.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(catalogo.contains { $0.id == "seccion:inventario" })
        #expect(catalogo.contains { $0.id == "modelo:m1" })
        #expect(catalogo.contains { $0.id == "generacion:g1" })
    }

    // MARK: - Teclado de la paleta

    @Test("↑ y ↓ mueven, ⌘↩ y ⌥↩ hacen lo segundo y lo tercero, Escape cierra y el resto sigue siendo del campo")
    func teclasDeLaPaleta() {
        #expect(AccionTeclaPaleta.de(codigo: 126) == .mover(-1))
        #expect(AccionTeclaPaleta.de(codigo: 125) == .mover(1))
        #expect(AccionTeclaPaleta.de(codigo: 53) == .cerrar)
        // Las flechas llevan siempre estas marcas además de los modificadores que se pulsan.
        #expect(AccionTeclaPaleta.de(codigo: 125, modificadores: [.numericPad, .function]) == .mover(1))
        for retorno: UInt16 in [36, 76] {
            #expect(AccionTeclaPaleta.de(codigo: retorno) == nil, "Retorno envía el campo")
            #expect(AccionTeclaPaleta.de(codigo: retorno, modificadores: .command) == .accion(1))
            #expect(AccionTeclaPaleta.de(codigo: retorno, modificadores: .option) == .accion(2))
        }
        // ← →, Inicio, Fin y las letras: el cursor del campo sigue funcionando.
        for codigo: UInt16 in [123, 124, 115, 119, 0] { #expect(AccionTeclaPaleta.de(codigo: codigo) == nil) }
        // Con ⌘, ⌥ o ⌃ la paleta no roba los atajos de edición (⌘←, ⌥→, ⌃A…).
        for codigo: UInt16 in [126, 125, 53, 123, 124] {
            for tecla: NSEvent.ModifierFlags in [.command, .option, .control] {
                #expect(AccionTeclaPaleta.de(codigo: codigo, modificadores: tecla) == nil)
            }
        }
    }

    @Test("Cada fila enseña lo que es, el atajo vigente y nunca un número entre corchetes")
    func filasConSuVisual() throws {
        let modelo = filaModelo("qwen3-8b", nombre: "Qwen 3 8B", motor: "mtplx", modalidades: ["texto"])
        let catalogo = CatalogoPaleta.entradas(modelos: [modelo], atajo: { $0 == "ver.seccion.inicio" ? "⌘1" : nil },
                                               cargado: { $0.id == modelo.id })
        let inicio = try #require(catalogo.first { $0.id == "seccion:inicio" })
        #expect(inicio.atajo == "⌘1" && inicio.visual == .icono(.inicio, .inicio))
        #expect(catalogo.allSatisfy { $0.atajo?.contains("[") != true })
        let fila = try #require(catalogo.first { $0.id == "modelo:\(modelo.id)" })
        #expect(fila.visual == .modelo(id: modelo.modelo.idBackend, nombre: "Qwen 3 8B") && fila.estado != nil)
        let laca = try #require(catalogo.first { $0.id == "accion:tema-laca" })
        #expect(laca.visual == .estilo(BaseEstilo(.laca)))
    }

    @Test("Cargar un modelo sale suelto solo si se busca por el verbo: si no, ya está en el pie de su fila")
    func comandoDeModeloSinRepetir() {
        let modelo = filaModelo("qwen3-8b", nombre: "Qwen 3 8B", motor: "mtplx", modalidades: ["texto"])
        let comando = EntradaPaleta(id: "\(CatalogoPaleta.prefijoComandoModelo)\(modelo.id):cargar", familia: .accion,
                                    titulo: "Cargar Qwen 3 8B", visual: .icono(.uso, .accion), destino: .accion(.alternarNavegacion))
        let catalogo = CatalogoPaleta.entradas(modelos: [modelo]) + [comando]
        #expect(!CatalogoPaleta.filtrar("qwen", en: catalogo).contains(comando))
        #expect(CatalogoPaleta.filtrar("cargar qwen", en: catalogo).contains(comando))
    }

    @Test("Con lo escrito siempre se puede preguntar al Asistente o buscar por significado")
    func conLoEscrito() {
        #expect(CatalogoPaleta.conLoEscrito("  ").isEmpty)
        #expect(CatalogoPaleta.conLoEscrito(" gatos ").map(\.destino)
                == [.accion(.preguntar("gatos")), .accion(.buscarSignificado("gatos"))])
    }

    @Test("Un atajo se parte en las teclas que hay que pulsar")
    func teclasDibujadas() {
        #expect(TeclasBrida.separar("⌘K") == ["⌘", "K"])
        #expect(TeclasBrida.separar("⌘⌃⇧F") == ["⌘", "⌃", "⇧", "F"])
        #expect(TeclasBrida.separar("⌘ Retorno") == ["⌘", "Retorno"])
        #expect(TeclasBrida.separar("Esc") == ["Esc"])
    }

    // MARK: - Enviar a…

    @Test("Un modelo de texto ofrece benchmark; uno de imagen no")
    func benchmarkSoloTexto() {
        let texto = filaModelo("t1", nombre: "Texto", motor: "mtplx", modalidades: ["texto"])
        let imagen = filaModelo("i1", nombre: "Imagen", motor: "comfyui", modalidades: ["imagen"])
        let entidad = IdFichaUniversal(tipo: .modelo, referencia: texto.id)
        let destinos = ReglasEnvioA.destinos(
            entidad: entidad, modelo: texto, generacion: nil, proyectos: [], hayMuestraVoz: false)
        #expect(destinos.map(\.tipo) == [.benchmark])
        let sinTexto = ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .modelo, referencia: imagen.id),
            modelo: imagen, generacion: nil, proyectos: [], hayMuestraVoz: false)
        #expect(sinTexto.isEmpty)
    }

    @Test("Una generación ofrece proyecto, retake y clonación solo cuando aplican")
    func generacionDestinos() throws {
        let generacion = try generacionDeFixture(tipo: "audio_voz")
        let proyecto = ProyectoLocal(nombre: "Campaña")
        let entidad = IdFichaUniversal(tipo: .generacion, referencia: generacion.jobId)

        let conMuestra = ReglasEnvioA.destinos(
            entidad: entidad, modelo: nil, generacion: generacion,
            proyectos: [proyecto], hayMuestraVoz: true)
        #expect(conMuestra.map(\.tipo) == [.proyecto, .retake, .clonacionVoz])
        #expect(conMuestra.first?.proyectoID == proyecto.id)

        let sinMuestra = ReglasEnvioA.destinos(
            entidad: entidad, modelo: nil, generacion: generacion,
            proyectos: [proyecto], hayMuestraVoz: false)
        #expect(sinMuestra.map(\.tipo) == [.proyecto, .retake])
    }

    @Test("Un proyecto que ya tiene la generación no se repite como destino")
    func proyectoYaAsociado() throws {
        let generacion = try generacionDeFixture(tipo: "imagen")
        let proyecto = ProyectoLocal(nombre: "Campaña",
                                     trabajos: [ReglasEnvioA.referenciaEnProyecto(generacion)])
        let destinos = ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .generacion, referencia: generacion.jobId),
            modelo: nil, generacion: generacion,
            proyectos: [proyecto], hayMuestraVoz: false)
        #expect(!destinos.contains { $0.tipo == .proyecto })
        #expect(destinos.contains { $0.tipo == .retake })
    }

    @Test("Otras entidades no inventan destinos")
    func otrasEntidadesVacias() {
        let destinos = ReglasEnvioA.destinos(
            entidad: IdFichaUniversal(tipo: .motor, referencia: "mtplx"),
            modelo: nil, generacion: nil, proyectos: [], hayMuestraVoz: false)
        #expect(destinos.isEmpty)
    }

    @Test("La referencia de proyecto usa el tipo de la Galería, no el del contrato")
    func referenciaDeProyecto() throws {
        let voz = try generacionDeFixture(tipo: "audio_voz")
        let imagen = try generacionDeFixture(tipo: "imagen")
        #expect(ReglasEnvioA.referenciaEnProyecto(voz) == "voz/\(voz.jobId)")
        #expect(ReglasEnvioA.referenciaEnProyecto(imagen) == "imagen/\(imagen.jobId)")
    }

    @Test("Deshacer ejecuta la vuelta atrás registrada y limpia el aviso")
    func deshacerAviso() {
        let registro = RegistroEnviosA.compartido
        registro.cerrar()
        var deshecho = false
        registro.registrar("En Proyecto") { deshecho = true }
        #expect(registro.aviso?.texto == "En Proyecto")
        #expect(registro.aviso?.deshacer != nil)
        registro.ejecutarDeshacer()
        #expect(deshecho)
        #expect(registro.aviso == nil)
    }

    // MARK: - Ayudas

    private func filaModelo(_ id: String, nombre: String, motor: String?,
                            modalidades: [String]) -> FilaModelo {
        let snapshot = ModeloSnapshot(
            idBackend: id, nombre: nombre, motor: motor, servidorPropio: false,
            activo: false, trabajando: false, ramGib: nil, usuarios: [],
            contexto: nil, vision: false, opcionesContexto: [],
            razonamiento: nil, razonamientoForzar: false, nivelesRazonamiento: [],
            motores: [], motorElegido: nil, tokS: nil)
        return FilaModelo(
            resumen: ResumenModelo.construir(modelo: snapshot, medidas: nil, pruebas: []),
            medicion: nil,
            modalidades: modalidades)
    }

    private func elementoGaleria(jobId: String, tipo: String, prompt: String) -> ElementoGaleria {
        ElementoGaleria(
            jobId: jobId, tipo: tipo, estado: "Completada",
            textos: TextosGeneracion(prompt: prompt))
    }

    /// Usa una receta real de la fixture de `generaciones` para que
    /// `reutilizable` sea cierto sin inventar un contrato de generación.
    private func generacionDeFixture(tipo: String) throws -> ElementoGaleria {
        let respuesta = try Fixture.decodificar(RespuestaListarGeneraciones.self, "generaciones_listar")
        return try #require(respuesta.elementos.first { $0.tipo == tipo && $0.receta != nil })
    }
}
