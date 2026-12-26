//
//  CivitaiFidelidadTests — galería, visor, versiones, metadatos, instalación y
//  «Actualización» de Civitai. Sin red: fixtures y funciones puras.
//

import Foundation
import GestorModelosCore
import Synchronization
import Testing
@testable import GestorModelos

@Suite("Fidelidad de Civitai", .estadoDePruebaPropio)
struct CivitaiFidelidadTests {
    private static let raizApp = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let raiz = raizApp.appendingPathComponent("Sources/GestorModelos")

    private func fuente(_ relativa: String) throws -> String {
        try String(contentsOf: Self.raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    private func fichaR1() throws -> ItemCatalogo {
        let url = Bundle.module.url(forResource: "civitai-ficha-4384", withExtension: "json",
                                    subdirectory: "ContratosReales")
            ?? Bundle.module.url(forResource: "civitai-ficha-4384", withExtension: "json")
        let datos = try Data(contentsOf: try #require(url))
        let respuesta = try JSONDecoder().decode(RespuestaExplorar.self, from: datos)
        return try #require(respuesta.items.first)
    }


    @Test("La rejilla va de una a cuatro columnas, nunca cinco")
    func columnasS40() {
        #expect(GaleriaCivitai.columnas(ancho: 200) == 1)
        #expect(GaleriaCivitai.columnas(ancho: 600) == 2)
        #expect(GaleriaCivitai.columnas(ancho: 1400) == 4)
        #expect(GaleriaCivitai.columnas(ancho: 4000) == 4)
    }

    @Test("La precarga cubre 600 pt por delante con la altura real de la tarjeta")
    func precarga600() {
        #expect(PrecargaMiniaturas.ventanaPuntos == 600)
        // Tarjeta de 300 pt de alto en 3 columnas: dos filas de 600 pt.
        #expect(PrecargaMiniaturas.tarjetasEnVentana(altoTarjeta: 300, columnas: 3) == 6)
        // Tarjeta baja (150 pt): cuatro filas de 600 pt, doce tarjetas.
        #expect(PrecargaMiniaturas.tarjetasEnVentana(altoTarjeta: 150, columnas: 3) == 12)
        // Nunca menos de una fila ni más del tope.
        #expect(PrecargaMiniaturas.tarjetasEnVentana(altoTarjeta: 5000, columnas: 2) == 2)
        #expect(PrecargaMiniaturas.tarjetasEnVentana(altoTarjeta: 10, columnas: 4)
                == PrecargaMiniaturas.maximo)
        #expect(PrecargaMiniaturas.tarjetasEnVentana(altoTarjeta: 0, columnas: 3) == 3)

        var urls: [URL?] = []
        for indice in 0..<40 {
            urls.append(URL(string: "https://image.civitai.com/a/width=450/\(indice).jpeg"))
        }
        let elegidas = PrecargaMiniaturas.seleccionar(urls, desde: 0, limite: 6)
        #expect(elegidas.count == 6)
        #expect(elegidas.first?.absoluteString.hasSuffix("/1.jpeg") == true)
    }

    @Test("La precarga de una tarjeta solo transforma la ventana inmediata")
    func precargaNoTransformaElCatalogoCompleto() {
        let elementos = Array(0..<10_000)
        var transformados = 0
        let reloj = ContinuousClock()
        let inicio = reloj.now
        let seleccion = PrecargaMiniaturas.seleccionar(
            elementos, desde: 4_000, limite: 6,
            miniatura: { indice in
                transformados += 1
                return URL(string: "https://image.civitai.com/a/width=450/\(indice).jpeg")
            }
        )
        let transcurrido = inicio.duration(to: reloj.now)

        print("temporizado; precarga de 6 en 10.000: \(transcurrido)")
        #expect(transcurrido < .seconds(1), "la selección acotada debe terminar antes de un segundo")
        #expect(transformados == 6, "la aparición de una tarjeta no debe transformar los 10.000 resultados")
        #expect(seleccion.map(\.lastPathComponent) == (4_001...4_006).map { "\($0).jpeg" })
    }

    @Test("La miniatura va a 450 en el CDN de Civitai y respeta la lista de hosts")
    func miniatura450() throws {
        let url = try #require(PoliticaImagenes.miniatura(
            "https://image.civitai.com/x/width=1280/1777041.jpeg"))
        #expect(url.absoluteString.contains("/width=450/"))
        #expect(url.absoluteString.contains("1777041.jpeg"))
        #expect(PoliticaImagenes.miniatura("https://evil.io/width=450/a.jpeg") == nil)
        // Un ancho fuera de la lista cerrada no se inventa.
        let base = try #require(URL(string: "https://image.civitai.com/x/width=450/1.jpeg"))
        #expect(PoliticaImagenes.variante(base, ancho: 333) == base)
        #expect(PoliticaImagenes.maxBytesMiniatura >= 226 * 1024, "hay portadas de 200 y 226 KB")
        #expect(!ErrorImagen.demasiadoGrande.sePuedeReintentar && !ErrorImagen.respuesta(404).sePuedeReintentar)
        #expect(ErrorImagen.respuesta(503).sePuedeReintentar)
    }

    @Test("El desplazamiento infinito pide a 600 pt del final, una vez por cursor")
    func infinito() {
        #expect(GaleriaCivitai.debePedir(distanciaAlFinal: 600, cursor: "c1",
                                         cargando: false, yaPedido: nil))
        #expect(GaleriaCivitai.debePedir(distanciaAlFinal: 120, cursor: "c1",
                                         cargando: false, yaPedido: nil))
        #expect(!GaleriaCivitai.debePedir(distanciaAlFinal: 601, cursor: "c1",
                                          cargando: false, yaPedido: nil))
        #expect(!GaleriaCivitai.debePedir(distanciaAlFinal: 100, cursor: "c1",
                                          cargando: false, yaPedido: "c1"))
        #expect(!GaleriaCivitai.debePedir(distanciaAlFinal: 100, cursor: nil,
                                          cargando: false, yaPedido: nil))
        #expect(!GaleriaCivitai.debePedir(distanciaAlFinal: 100, cursor: "c1",
                                          cargando: true, yaPedido: nil))
    }

    @Test("Si el filtro local vacía la página, avanza hasta 20 páginas y lo explica")
    @MainActor
    func paginasVacias() async throws {
        #expect(PaginacionCivitai.maximoPaginasVacias == 20)
        #expect(PaginacionCivitai.debeAvanzar(visibles: 0, cursor: "c", paginasPedidas: 0, cargando: false))
        #expect(PaginacionCivitai.debeAvanzar(visibles: 0, cursor: "c", paginasPedidas: 19, cargando: false))
        #expect(!PaginacionCivitai.debeAvanzar(visibles: 0, cursor: "c", paginasPedidas: 20, cargando: false))
        #expect(!PaginacionCivitai.debeAvanzar(visibles: 3, cursor: "c", paginasPedidas: 0, cargando: false))
        #expect(!PaginacionCivitai.debeAvanzar(visibles: 0, cursor: nil, paginasPedidas: 0, cargando: false))
        #expect(!PaginacionCivitai.debeAvanzar(visibles: 0, cursor: "c", paginasPedidas: 0, cargando: true))

        #expect(PaginacionCivitai.agotado(visibles: 0, cursor: nil, paginasPedidas: 0))
        #expect(!PaginacionCivitai.agotado(visibles: 2, cursor: nil, paginasPedidas: 0))
        #expect(PaginacionCivitai.agotado(visibles: 0, cursor: "c", paginasPedidas: 20))
        #expect(!PaginacionCivitai.agotado(visibles: 0, cursor: "c", paginasPedidas: 19))

        let mensaje = PaginacionCivitai.mensajeAgotado(paginas: 20, consulta: "flux")
        #expect(mensaje.contains("20"))
        #expect(mensaje.contains("flux"))
    }

    /// Las opciones de los filtros se piden aparte, sin hacer esperar a la lista: su consulta sale cuando le toca.
    @MainActor
    private func alSalir(_ hecho: () -> Bool) async {
        for _ in 0..<1_000 where !hecho() { await Task.yield() }
    }

    @Test("El almacén avanza páginas vacías con el cursor del backend, sin inventarlo")
    @MainActor
    func avanceReal() async throws {
        // Civitai exige cursor firmado con texto: la app cae al filtro local y,
        // como cada página trae ajenos, avanza hasta el tope de 20.
        let ejecutor = EjecutorSiempreAjeno()
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: ejecutor))
        await almacen.buscar(proveedor: .civitai, consulta: "zzz", filtros: FiltrosExplorador())
        #expect(almacen.civitai.notaBusqueda?.contains("filtrados por «zzz»") == true)
        #expect(almacen.civitai.items.isEmpty)
        #expect(almacen.civitai.filtroLocal == "zzz")

        await almacen.cargarMas(proveedor: .civitai)

        // El respaldo local deja cada página vacía y el avance se detiene al tope.
        #expect(almacen.civitai.items.isEmpty)
        #expect(almacen.civitai.paginasVacias == PaginacionCivitai.maximoPaginasVacias)
        #expect(almacen.civitai.cursor != nil)
        // 2 peticiones de la búsqueda (rechazo por texto + respaldo local), 1 de
        // enums de Civitai y las 20 del avance.
        await alSalir { ejecutor.peticiones >= 23 }
        #expect(ejecutor.peticiones == 23)
    }

    @Test("La modalidad en la consulta conserva el avance de páginas")
    @MainActor
    func avanceConModalidad() async throws {
        let ejecutor = EjecutorModalidadFiltrada()
        let almacen = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: ejecutor))
        await almacen.buscar(proveedor: .civitai, consulta: "", filtros: FiltrosExplorador(),
                             modalidades: ["video"])
        // El backend filtra: la app no se queda la primera página vacía.
        #expect(almacen.civitai.modalidades == ["video"])
        #expect(ejecutor.modalidadesEnviadas == [["video"]])
        #expect(almacen.civitai.items.isEmpty)

        await almacen.cargarMas(proveedor: .civitai)

        #expect(almacen.civitai.items.isEmpty)
        #expect(almacen.civitai.paginasVacias == PaginacionCivitai.maximoPaginasVacias)
        // Las páginas del avance repiten la modalidad: el cursor sigue siendo suyo.
        #expect(ejecutor.modalidadesEnviadas.dropFirst().allSatisfy { $0 == ["video"] })
        // 1 de enums, 1 de la búsqueda y las 20 del avance.
        await alSalir { ejecutor.peticiones >= 22 }
        #expect(ejecutor.peticiones == 22)
    }

    @Test("El vacío del filtro aplicado se explica en vez de una rejilla muda")
    func vacioExplicado() throws {
        let galeria = try fuente("GaleriaCivitai.swift")
        #expect(galeria.contains("PaginacionCivitai.agotado"))
        #expect(galeria.contains("PaginacionCivitai.mensajeAgotado"))
        #expect(galeria.contains("zona02b.galeriacivitaiswift.009"))
        // Estado de carga propio de la página siguiente.
        #expect(galeria.contains("EstadoCargando(seccion: TextosZona02b.texto(\"zona02b.galeriacivitaiswift.008\")"))
    }


    @Test("El visor pide 1280 solo si la pantalla tiene 1300 pt o más; si no, 768")
    func anchoVisor() {
        #expect(PoliticaImagenes.anchoVisor(pantallaVisible: 1920) == 1280)
        #expect(PoliticaImagenes.anchoVisor(pantallaVisible: 1300) == 1280)
        #expect(PoliticaImagenes.anchoVisor(pantallaVisible: 1299) == 768)
        #expect(PoliticaImagenes.anchoVisor(pantallaVisible: 900) == 768)

        let muestra = MuestraGaleria(
            miniatura: "https://image.civitai.com/x/width=450/a.jpeg",
            grande: "https://image.civitai.com/x/width=1280/a.jpeg",
            video: nil, ancho: 512, alto: 768, nsfwLevel: 1, tipo: "imagen",
            meta: nil, tieneMeta: false)
        let visor = VisorMuestrasCivitai(muestras: [muestra], indice: .constant(0), nombre: "Prueba")
        #expect(visor.muestras.count == 1)
    }

    @Test("La receta completa incluye sampler, scheduler, tamaño, CFG y recursos")
    func recetaCompleta() throws {
        let item = try fichaR1()
        let muestra = try #require(item.galeria?.first)
        let receta = try #require(muestra.meta)
        let texto = RecetaCivitai.textoCompleto(receta)
        #expect(texto.contains("Sampler: DPM++ SDE Karras"))
        #expect(texto.contains("hash "))
        #expect(texto.contains("Size: 512 × 768"))
        #expect(texto.contains("CFG scale:"))
        #expect(texto.contains("Resource: more_details"))
        #expect(texto.contains("weight 0.5"))

        // La receta se pinta como texto plano: sin Markdown ni enlaces activos.
        let visor = try fuente("FichaCivitai+Visor.swift")
        #expect(visor.contains("Text(verbatim: valor)"))
        #expect(visor.contains("TextosZona02a.t(\"zona02a.fichacivitaivisorswift.021\")"))
        #expect(!visor.contains("AttributedString(markdown:"))
        // Cada campo se copia por separado.
        #expect(visor.contains("BotonCopiarCivitai(texto: valor"))
    }

    @Test("El visor solo pide la imagen grande y el Esc vuelve a la tarjeta")
    func visorYFoco() throws {
        let visor = try fuente("FichaCivitai+Visor.swift")
        #expect(visor.contains("urlGrande"))
        #expect(visor.contains("PoliticaImagenes.variante(base, ancho: anchoVisor)"))
        let galeria = try fuente("GaleriaCivitai.swift")
        #expect(galeria.contains("idParaRestaurar"))
        #expect(galeria.contains("focoResultado = id"))
    }


    @Test("Cambiar de versión usa su galería y conserva la receta por id de muestra")
    func versionCambiaMuestras() throws {
        let item = try fichaR1()
        let versiones = item.versionesCivitai
        #expect(versiones.count >= 2)
        let primera = try #require(versiones.first)
        let segunda = try #require(versiones.dropFirst().first)

        let dePrimera = item.muestras(versionId: primera.id, adultos: true)
        let deSegunda = item.muestras(versionId: segunda.id, adultos: true)
        #expect(!dePrimera.isEmpty)
        #expect(!deSegunda.isEmpty)
        // Las dos galerías son distintas: cambiar de versión cambia la imagen.
        #expect(dePrimera.first?.id != deSegunda.first?.id)

        // La receta se conserva cuando la galería de la versión no la trae: se
        // empareja por id de muestra con la galería general.
        let conReceta = try #require(item.galeria?.first { $0.meta != nil })
        var copia = item
        copia.galeria = [conReceta]
        let versionX = try JSONDecoder().decode(VersionCivitai.self, from: Data("""
        {"id":"v-x","nombre":"X","base_model":"SD 1.5","publicada":null,"descripcion":null,
         "availability":"Public","acceso_anticipado":false,"acceso_anticipado_hasta":null,
         "palabras_entrenadas":[],"archivos":[],"galeria":[],"descripcion_enlaces":[],
         "instalado":false}
        """.utf8))
        copia.versiones = [versionX]
        // La galería de la versión vacía cae en la general, que sí trae la receta.
        let emparejada = copia.muestras(versionId: "v-x", adultos: true)
        #expect(emparejada.count == 1)
        #expect(emparejada.first?.meta != nil)
    }

    @Test("El selector de versión lleva nombre, base, fecha y palabras copiables")
    func selectorVersion() throws {
        let item = try fichaR1()
        let opciones = VersionesCivitai.opciones(item.versionesCivitai)
        #expect(opciones.count == item.versionesCivitai.count)
        let version = try #require(item.versionActual)
        #expect(VersionesCivitai.titulo(version).contains(version.nombre ?? "Versión"))
        let ficha = try fuente("FichaCivitai+Versiones.swift")
        for campo in ["TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.002\")", "TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.007\")", "TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.008\")", "FichaPalabraCivitai"] {
            #expect(ficha.contains(campo), "falta \(campo) en el selector de versión")
        }
        // Un archivo sin escaneo limpio queda bloqueado y dice por qué.
        #expect(ficha.contains("TextosZona02a.t(\"zona02a.fichacivitaiversionesswift.020\""))
        #expect(ficha.contains("TextosZona02a.t(\"civitai.archivo.sin-escaneo\")"))
    }


    @Test("La matriz comercial tiene las cuatro filas de Civitai, con «Any»")
    func matrizAny() throws {
        let item = try fichaR1()
        let filas = PresentacionLicenciaCivitai.matriz(item.permisosCivitai)
        #expect(filas.map(\.clave) == ["any", "image", "rentcivit", "sell"])
        #expect(filas.first?.titulo == "Cualquier uso comercial")
        // La licencia nunca se resume como «libre» si una fila lo niega.
        #expect(filas.contains { $0.permite == false })
        #expect(PresentacionLicenciaCivitai.resumen(item.permisosCivitai) == nil)
        #expect(PresentacionLicenciaCivitai.algunaNiega(item.permisosCivitai))
    }

    @Test("Etiquetas con cuatro visibles y el contador con icono")
    func etiquetas() throws {
        #expect(DatosModeloCivitai.etiquetasVisibles == 4)
        let ficha = try fuente("FichaCivitai+Versiones.swift")
        #expect(ficha.contains("EtiquetasCivitaiVista"))
        // La acción de plegar/desplegar se dibuja con IconoBrida; el contador
        // va como texto. Ningún carácter `−` ni `+N` hace de icono.
        #expect(ficha.contains(".plegarEtiquetas"))
        #expect(ficha.contains(".desplegarEtiquetas"))
        #expect(!ficha.contains("\"−\""))
        #expect(!ficha.contains("+\\("))
        #expect(ficha.contains("etiquetasVisibles"))
    }

    @Test("La descripción se sanea y sus enlaces solo pasan si son https de la lista")
    func descripcionSaneada() throws {
        let item = try fichaR1()
        #expect(item.descripcion?.isEmpty == false)
        let texto = try #require(item.descripcion)
        let lineas = MarkdownSaneado.lineas(texto)
        #expect(!lineas.isEmpty)
        // Nunca queda una URL cruda ni un enlace Markdown activo.
        #expect(!lineas.contains { $0.texto.contains("http://") || $0.texto.contains("https://") })
        #expect(!lineas.contains { $0.texto.contains("](") })

        let enlaces = try #require(item.descripcionEnlaces)
        let seguros = enlaces.filter {
            EnlacesBrida.seguro($0.url, hosts: DescripcionModeloCivitaiVista.hostsPermitidos) != nil
        }
        #expect(!seguros.isEmpty)
        #expect(EnlacesBrida.seguro("http://patreon.com/x",
                                    hosts: DescripcionModeloCivitaiVista.hostsPermitidos) == nil)
        #expect(EnlacesBrida.seguro("https://evil.io/x",
                                    hosts: DescripcionModeloCivitaiVista.hostsPermitidos) == nil)

        let ficha = try fuente("FichaCivitai+Versiones.swift")
        #expect(ficha.contains("DescripcionModeloCivitaiVista"))
        #expect(ficha.contains("LectorMarkdownBrida"))
    }


    @Test("Cada uno de los diez tipos da su carpeta esperada")
    func carpetasPorTipo() {
        let esperadas: [TipoArtefactoCivitai: String] = [
            .checkpoint: "checkpoints", .lora: "loras", .locon: "loras", .dora: "loras",
            .vae: "vae", .textualInversion: "embeddings", .controlnet: "controlnet",
            .upscaler: "upscale_models", .hypernetwork: "hypernetworks",
            .motionModule: "animatediff_models",
        ]
        #expect(TipoArtefactoCivitai.allCases.count == 10)
        for (tipo, carpeta) in esperadas {
            #expect(tipo.carpeta == carpeta, "tipo \(tipo.rawValue)")
            #expect(CarpetasCivitai.carpeta(raiz: "/r", tipo: tipo, base: "SD 1.5")
                    == "/r/\(carpeta)/SD 1.5")
            #expect(CarpetasCivitai.carpeta(raiz: "/r", tipo: tipo, base: nil) == "/r/\(carpeta)")
        }
        // Un tipo desconocido no cae en «checkpoints».
        #expect(TipoArtefactoCivitai.desde("Pony") == nil)
        #expect(TipoArtefactoCivitai.desde("LORA") == .lora)
        #expect(TipoArtefactoCivitai.desde("textual_inversion") == .textualInversion)
        #expect(CarpetasCivitai.tipo(deCarpeta: "/r/upscale_models") == .upscaler)
    }

    @Test("Los formatos ejecutables sin escaneo limpio no se confirman")
    func escaneoEjecutable() throws {
        #expect(VistaPlanCatalogo.formatoEjecutable("pt"))
        #expect(VistaPlanCatalogo.formatoEjecutable("ckpt"))
        #expect(VistaPlanCatalogo.formatoEjecutable("bin"))
        #expect(!VistaPlanCatalogo.formatoEjecutable("safetensors"))
        #expect(!VistaPlanCatalogo.formatoEjecutable("gguf"))
        #expect(!VistaPlanCatalogo.formatoEjecutable(nil))

        let pendiente = try JSONDecoder().decode(ArchivoPlan.self, from: Data(
            #"{"id":1,"nombre":"viejo.ckpt","ruta":null,"formato":"ckpt","cuantizacion":null,"bytes":10,"sha256":null,"pickle_scan":"Pending","virus_scan":"Success","principal":true}"#.utf8))
        let limpio = try JSONDecoder().decode(ArchivoPlan.self, from: Data(
            #"{"id":2,"nombre":"pesos.safetensors","ruta":null,"formato":"safetensors","cuantizacion":null,"bytes":10,"sha256":null,"pickle_scan":"Success","virus_scan":"Success","principal":true}"#.utf8))
        let sinDato = try JSONDecoder().decode(ArchivoPlan.self, from: Data(
            #"{"id":3,"nombre":"otro.pt","ruta":null,"formato":"pt","cuantizacion":null,"bytes":10,"sha256":null,"pickle_scan":null,"virus_scan":null,"principal":true}"#.utf8))
        #expect(VistaPlanCatalogo.archivosSinConfirmar([pendiente]).count == 1)
        #expect(VistaPlanCatalogo.archivosSinConfirmar([limpio]).isEmpty)
        #expect(VistaPlanCatalogo.archivosSinConfirmar([sinDato]).count == 1)
        #expect(VistaPlanCatalogo.archivosSinConfirmar([pendiente, limpio, sinDato]).count == 2)
    }

    @Test("El plan pinta el tipo, la carpeta por tipo y el archivo que lo acompaña")
    func planPorTipo() throws {
        let plan = try Fixture.decodificar(RespuestaPlan.self, "plan_exito")
        #expect(VistaPlanCatalogo.carpetaEsperada(
            tipo: .lora, base: nil, raiz: "/volumen-simulado/AI/imagen")
            .contains("/imagen/loras"))
        #expect(VistaPlanCatalogo.carpetaEsperada(
            tipo: .textualInversion, base: "SD 1.5", raiz: "/r").hasSuffix("/embeddings/SD 1.5"))

        let codigo = try fuente("VistaPlanCatalogo.swift")
        for marca in ["plan-catalogo.carpeta-por-tipo", "plan-catalogo.tipo", "VistaSidecarPlan", "archivosSinConfirmar",
                      "tipoArtefacto"] {
            #expect(codigo.contains(marca), "falta \(marca) en el plan")
        }
        #expect(plan.archivos.count == 1)
    }

    @Test("La ficha pasa el tipo declarado por `explorar` al plan")
    func tipoDesdeFicha() throws {
        let item = try fichaR1()
        #expect(TipoArtefactoCivitai.desde(item.tipo) == .checkpoint)
        let ficha = try fuente("FichaCivitai+Versiones.swift")
        #expect(ficha.contains("tipoArtefacto: TipoArtefactoCivitai.desde(item.tipo)"))
    }


    @Test("Una versión instalada antigua muestra «Actualización» y enlaza un plan")
    func actualizacionConFixture() throws {
        var cuerpo = try Fixture.objeto("civitai_ficha_instalado")
        var items = try #require(cuerpo["items"] as? [[String: Any]])
        items[0]["actualizacion_disponible"] = true
        cuerpo["items"] = items
        let item = try #require(
            try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(cuerpo)).items.first)

        #expect(InsigniasCivitai.tieneActualizacion(item))
        #expect(item.instaladoItem == true)
        // La versión instalada se nombra; la disponible es la primera no instalada.
        #expect(InsigniasCivitai.versionInstalada(item)?.contains("v3.0 manga-like") == true)
        let disponible = try #require(InsigniasCivitai.versionDisponible(item))
        #expect(disponible.instalado != true)
        #expect(disponible.archivoPrincipal != nil)
        #expect(InsigniasCivitai.resumenActualizacion(item).contains("instalada"))

        // La tarjeta y la ficha pintan la insignia; el plan enlazado está en la ficha.
        let tarjeta = try fuente("TarjetaCivitai.swift")
        #expect(tarjeta.contains("InsigniasCivitai.tieneActualizacion(item)"))
        #expect(tarjeta.contains("TextosZona02c.t(\"civitai.insignia.actualizacion\")"))
        #expect(tarjeta.contains("TextosZona02c.t(\"civitai.insignia.acceso-anticipado\")"))
        let ficha = try fuente("FichaCivitai+Versiones.swift")
        #expect(ficha.contains("Planificar la actualización"))
        #expect(ficha.contains("versionElegidaExterna"))
    }

    @Test("Sin actualización declarada no se pinta nada y no se inventa versión")
    func sinActualizacion() throws {
        let item = try fichaR1()
        #expect(!InsigniasCivitai.tieneActualizacion(item))
        #expect(!InsigniasCivitai.tieneAccesoAnticipado(item))
        #expect(InsigniasCivitai.versionDisponible(item) == nil)
        #expect(InsigniasCivitai.accesoAnticipadoDetalle(item) == nil)
        #expect(InsigniasCivitai.resumenActualizacion(item) == "Sin actualización declarada")
    }

    @Test("Acceso anticipado con fecha se muestra con su día")
    func accesoAnticipado() throws {
        var cuerpo = try Fixture.objeto("civitai_ficha")
        var items = try #require(cuerpo["items"] as? [[String: Any]])
        items[0]["acceso_anticipado"] = true
        items[0]["acceso_anticipado_hasta"] = "2026-12-24T10:00:00Z"
        cuerpo["items"] = items
        let item = try #require(
            try JSONDecoder().decode(RespuestaExplorar.self, from: Fixture.datos(cuerpo)).items.first)
        #expect(InsigniasCivitai.tieneAccesoAnticipado(item))
        let detalle = try #require(InsigniasCivitai.accesoAnticipadoDetalle(item))
        #expect(detalle.hasPrefix("hasta "))
        #expect(detalle.contains("24/12/26"))
    }
}

extension TipoArtefactoCivitai {
    /// Caso real: `textualInversion`.
    static var repositorioEmbedding: TipoArtefactoCivitai { .textualInversion }
}

/// Devuelve siempre un modelo ajeno a la consulta y un cursor nuevo hasta agotar
/// el margen: mide el avance de páginas vacías sin red.
private nonisolated final class EjecutorSiempreAjeno: EjecutorBackend, @unchecked Sendable {
    private let contador = Mutex(0)

    init() {}

    var peticiones: Int { contador.withLock { $0 } }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .explorar else { throw DobleAlmacenError.sinRespuesta(orden) }
        let numero = contador.withLock { valor -> Int in
            valor += 1
            return valor
        }
        // Civitai real: texto sin cursor firmado se rechaza.
        let peticion = (try? JSONSerialization.jsonObject(with: jsonStdin ?? Data())) as? [String: Any]
        if let consulta = peticion?["consulta"] as? String, !consulta.isEmpty {
            throw ErrorCatalogo.fallo(codigo: "entrada", mensaje: "búsqueda Civitai exige cursor")
        }
        var cuerpo = try Fixture.objeto("civitai_buscar_exito")
        var items = try #require(cuerpo["items"] as? [[String: Any]])
        items[0]["nombre"] = "Paisaje ajeno \(numero)"
        items[0]["tags"] = ["paisaje"]
        items[0]["id"] = "ajeno-\(numero)"
        cuerpo["items"] = [items[0]]
        cuerpo["siguiente_cursor"] = "mc1:pagina\(numero + 1)"
        return RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: try Fixture.datos(cuerpo))
    }
}

/// Civitai con un filtro de modalidad aplicado por el backend: cada página
/// vuelve vacía pero con cursor. Registra la modalidad que viaja en cada consulta.
private nonisolated final class EjecutorModalidadFiltrada: EjecutorBackend, @unchecked Sendable {
    private struct Registro: Sendable { var peticiones = 0; var modalidades: [[String]] = [] }
    private let registro = Mutex(Registro())

    init() {}

    var peticiones: Int { registro.withLock { $0.peticiones } }
    var modalidadesEnviadas: [[String]] { registro.withLock { $0.modalidades } }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .explorar else { throw DobleAlmacenError.sinRespuesta(orden) }
        let peticion = (try? JSONSerialization.jsonObject(with: jsonStdin ?? Data())) as? [String: Any]
        let operacion = peticion?["operacion"] as? String
        let filtros = peticion?["filtros_civitai"] as? [String: Any]
        let modalidades = filtros?["modalidades"] as? [String] ?? []
        let numero = registro.withLock { estado -> Int in
            estado.peticiones += 1
            if operacion == "buscar" { estado.modalidades.append(modalidades) }
            return estado.peticiones
        }
        var cuerpo = try Fixture.objeto("civitai_buscar_exito")
        cuerpo["items"] = []
        if operacion == "enums" {
            cuerpo["enums"] = ["tipos": ["Checkpoint"], "base_models": ["SDXL 1.0"]]
            cuerpo["siguiente_cursor"] = nil
        } else {
            cuerpo["siguiente_cursor"] = "mc1:pagina\(numero)"
        }
        return RespuestaRunner(orden: .explorar, codigoSalida: 0, datos: try Fixture.datos(cuerpo))
    }
}
