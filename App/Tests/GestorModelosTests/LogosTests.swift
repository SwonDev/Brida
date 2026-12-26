//
//  LogosTests.swift — logos oficiales verificados, cobertura sobre fixtures
//  reales del catálogo y recomendados, lista negra de avatares personales y
//  coincidencia segura por token completo.
//

import AppKit
import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Logos oficiales de proveedores y motores", .estadoDePruebaPropio)
struct LogosTests {
    /// Carpeta de logos del paquete, en el árbol de fuentes.
    static var carpetaLogos: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Resources/Logos")
    }

    static var carpetaFixtures: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
    }

    @Test("La lista de comprobación cubre todas las organizaciones principales y declara sinLogoDeMarca")
    func listaCompleta() {
        #expect(LogoProveedor.checklist.count == 56)
        let nombres = LogoProveedor.checklist.map(\.organizacion)
        #expect(Set(nombres).count == nombres.count)
        let sinMarca = Set(LogoProveedor.sinLogoDeMarca.map(\.elemento))
        #expect(sinMarca == ["seed-vc", "qwegn", "ccore", "lmstudio", "bionic", "trellis-silicon", "sushi", "uzu",
                             "nanoattention", "llama-blood", "transformers", "acemusic", "magenta-rt", "parakeet-mlx", "rifemetal", "sculta",
                             "dreamshaper", "lykon"])
    }

    @Test("Cada archivo oficial existe en disco, coincide con archivosOficiales y respeta la lista negra")
    func cadaLogoExiste() throws {
        for (_, logo) in LogoProveedor.checklist {
            let archivo = try #require(logo)
            let ruta = Self.carpetaLogos.appendingPathComponent(archivo)
            #expect(FileManager.default.fileExists(atPath: ruta.path), "Falta \(archivo)")
            #expect(LogoProveedor.archivosOficiales.contains(archivo.replacingOccurrences(of: ".png", with: "")),
                    "\(archivo) no está en archivosOficiales")
        }
        let enDisco = (try? FileManager.default.contentsOfDirectory(atPath: Self.carpetaLogos.path))?
            .filter { $0.hasSuffix(".png") }.sorted() ?? []
        let declarados = LogoProveedor.archivosOficiales.map { "\($0).png" }.sorted()
        #expect(enDisco == declarados, "discos: \(enDisco) · declarados: \(declarados)")

        // Lista negra de avatares personales rechazados: prohibidos en disco y en la tabla.
        for rechazado in LogoProveedor.avataresPersonalesRechazados.sorted() {
            let ruta = Self.carpetaLogos.appendingPathComponent("\(rechazado).png")
            #expect(!FileManager.default.fileExists(atPath: ruta.path),
                    "Avatar personal rechazado presente en disco: \(rechazado).png")
            #expect(!LogoProveedor.archivosOficiales.contains(rechazado),
                    "Avatar personal rechazado presente en archivosOficiales: \(rechazado)")
        }
    }

    @Test("Todo motor conocido tiene logo oficial o glifo neutro declarado en sinLogoDeMarca; ninguno cae en monograma")
    func todosLosMotoresTienenLogo() throws {
        #expect(NombreModelo.motoresConocidos.count >= 22)
        let sinMarcaDeclarados = Set(LogoProveedor.sinLogoDeMarca.map { LogoProveedor.normalizar($0.elemento) })
        for motor in NombreModelo.motoresConocidos.keys.sorted() {
            let clave = LogoProveedor.normalizar(motor)
            if LogoProveedor.motoresSinLogoDeMarca.contains(clave) {
                #expect(LogoProveedor.archivo(paraMotor: motor) == nil,
                        "Motor sin logo de marca no debería resolver a avatar: \(motor)")
                #expect(LogoProveedor.glifoSinLogoDeMarca(paraMotor: motor) != nil,
                        "Motor sin logo de marca debe resolver a glifo neutro de modalidad: \(motor)")
                #expect(sinMarcaDeclarados.contains(clave),
                        "Motor neutro no declarado en sinLogoDeMarca: \(motor)")
            } else {
                let archivo = try #require(LogoProveedor.archivo(paraMotor: motor),
                                           "Motor sin logo oficial ni glifo neutro: \(motor)")
                let ruta = Self.carpetaLogos.appendingPathComponent("\(archivo).png")
                #expect(FileManager.default.fileExists(atPath: ruta.path),
                        "Falta \(archivo).png para motor \(motor)")
            }
        }
        #expect(LogoProveedor.archivo(paraMotor: "rvc") == "rvc")
        #expect(LogoProveedor.glifoSinLogoDeMarca(paraMotor: "seed-vc") == .generarVoz)
        #expect(LogoProveedor.glifoSinLogoDeMarca(paraMotor: "qwegn") == .modalidadTexto)
        #expect(LogoProveedor.tooltipSinLogoOficial == "Sin logo oficial publicado")
    }

    @Test("Recorrido del fixture del catálogo real y de los fixtures de recomendados: ningún id conocido cae en monograma")
    func coberturaFixturesCatalogoYRecomendados() throws {
        // 1. Catálogo real, modalidades y servicios (sin exenciones)
        let urlCatalogo = Self.carpetaFixtures.appendingPathComponent("ContratosReales/catalogo-real.json")
        let dataCatalogo = try Data(contentsOf: urlCatalogo)
        let jsonCatalogo = try #require(JSONSerialization.jsonObject(with: dataCatalogo) as? [String: Any])
        var idsCatalogo: [String] = []
        for clave in ["catalogo", "modalidades", "servicios"] {
            if let lista = jsonCatalogo[clave] as? [String] { idsCatalogo.append(contentsOf: lista) }
        }
        #expect(idsCatalogo.count >= 45)
        let sinMarcaDeclarados = Set(LogoProveedor.sinLogoDeMarca.map { LogoProveedor.normalizar($0.elemento) })

        for id in idsCatalogo {
            if let archivo = LogoProveedor.archivo(para: id) {
                #expect(LogoProveedor.archivosOficiales.contains(archivo),
                        "Logo no declarado para \(id): \(archivo)")
            } else {
                #expect(LogoProveedor.glifoSinLogoDeMarca(para: id) != nil,
                        "ID real del catálogo sin logo oficial ni glifo neutro (caería en monograma): \(id)")
                #expect(Self.declaradoSinLogo(id, en: sinMarcaDeclarados),
                        "ID neutro del catálogo no declarado en sinLogoDeMarca: \(id)")
            }
        }
        let sd15 = "checkpoints/SD 1.5/DreamShaper8_pruned.safetensors"
        let xl = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
        #expect(LogoProveedor.archivo(para: sd15) == nil)
        #expect(LogoProveedor.archivo(para: xl) == nil)
        #expect(LogoProveedor.glifoSinLogoDeMarca(para: sd15) == .generarImagen)
        #expect(LogoProveedor.glifoSinLogoDeMarca(para: xl) == .generarImagen)

        // 2. Fixtures de recomendaciones reales (incluye sevren-ai/Embla1-4bit y ccore/CCORE-Web-Coder-4B)
        let fixturesRecomendados = [
            "ContratosReales/recomendaciones.json",
            "ContratosReales/magnitude-recomendaciones.json",
            "real_recomendaciones.json",
            "recomendaciones-senales.json",
            "recomendaciones_cache_real.json",
        ]
        var reposEncontrados: Set<String> = []
        func extraerRepos(_ objeto: Any) {
            if let dict = objeto as? [String: Any] {
                if let repo = dict["repo"] as? String, !repo.isEmpty {
                    reposEncontrados.insert(repo)
                }
                for valor in dict.values { extraerRepos(valor) }
            } else if let array = objeto as? [Any] {
                for item in array { extraerRepos(item) }
            }
        }
        for relativa in fixturesRecomendados {
            let url = Self.carpetaFixtures.appendingPathComponent(relativa)
            let data = try Data(contentsOf: url)
            extraerRepos(try JSONSerialization.jsonObject(with: data))
        }
        #expect(reposEncontrados.contains("sevren-ai/Embla1-4bit"))
        #expect(LogoProveedor.archivo(para: "sevren-ai/Embla1-4bit") == "sevren")
        #expect(LogoProveedor.archivo(para: "Aleph-Alpha/Kolibri-1.1-GGUF") == "alephalpha")
        #expect(LogoProveedor.archivo(para: "ccore/CCORE-Web-Coder-4B") == nil)
        #expect(LogoProveedor.glifoSinLogoDeMarca(para: "ccore/CCORE-Web-Coder-4B") == .modalidadTexto)

        for repo in reposEncontrados.sorted() {
            if let archivo = LogoProveedor.archivo(para: repo) {
                #expect(LogoProveedor.archivosOficiales.contains(archivo),
                        "Logo no declarado para \(repo): \(archivo)")
            } else {
                #expect(LogoProveedor.glifoSinLogoDeMarca(para: repo) != nil,
                        "Repo de recomendados sin logo oficial ni glifo neutro (caería en monograma): \(repo)")
                #expect(Self.declaradoSinLogo(repo, en: sinMarcaDeclarados),
                        "Repo neutro no declarado en sinLogoDeMarca: \(repo)")
            }
        }
    }

    @Test("Coincidencia por token completo con prioridad: palabras sueltas no asignan logos ajenos")
    func sinFalsosPositivosPorPalabraSuelta() {
        let ajenos = [
            "usuario/roadmap-7b",
            "usuario/map-reduce-3b",
            "usuario/my-edge-model",
            "usuario/edge-case-8b",
            "usuario/ace-coder-7b",
            "usuario/surface-ace-4b",
            "usuario/ling-bench-7b",
            "usuario/lingua-chat-8b",
            "usuario/Modelo-Casero",
            "",
        ]
        for id in ajenos {
            #expect(LogoProveedor.archivo(para: id) == nil,
                    "Falso positivo: \(id) resolvió a \(String(describing: LogoProveedor.archivo(para: id)))")
        }
        // DreamShaper y Lykon no tienen logo de marca: glifo neutro de imagen.
        #expect(LogoProveedor.archivo(para: "Lykon/DreamShaper") == nil)
        #expect(LogoProveedor.glifoSinLogoDeMarca(para: "Lykon/DreamShaper") == .generarImagen)
        #expect(LogoProveedor.glifoSinLogoDeMarca(para: "dreamshaper-xl-v2-turbo") == .generarImagen)
        #expect(LogoProveedor.glifoSinLogoDeMarca(para: "DreamShaper8_pruned") == .generarImagen)
        // Casos válidos con organización o bigrama/token completo siguen resolviendo correctamente.
        #expect(LogoProveedor.archivo(para: "Edge0/Edge0-8B-A1B-preview") == "edge0")
        #expect(LogoProveedor.archivo(para: "checkpoints/huggingface/ace_step_1.5_turbo_aio.safetensors") == "acestep")
        #expect(LogoProveedor.archivo(para: "acestep-1.5") == "acestep")
        #expect(LogoProveedor.archivo(para: "checkpoints/huggingface/yue2_3b_int8_convrot.safetensors") == "map")
        #expect(LogoProveedor.archivo(para: "multimodal-art-projection/YuE-s1-7B") == "map")
        #expect(LogoProveedor.archivo(para: "InclusionAI/Ling-3.0-tiny") == "antgroup")
        #expect(LogoProveedor.archivo(para: "rapid-mlx/Ling-3.0-tiny-MLX-4bit") == "rapidmlx")
        // Prioridad: la organización formal manda sobre tokens del nombre.
        #expect(LogoProveedor.archivo(para: "AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-GGUF") == "atomicchat")
    }

    /// Verifica que un identificador neutro tenga al menos un segmento o token declarado en `sinLogoDeMarca`.
    private static func declaradoSinLogo(_ id: String, en declarados: Set<String>) -> Bool {
        func coincide(_ clave: String) -> Bool {
            if declarados.contains(clave) { return true }
            // `LogoProveedor.glifoSinLogoDeMarca` reconoce variantes de DreamShaper por prefijo (p. ej. `DreamShaperXL`).
            return declarados.contains("dreamshaper") && clave.hasPrefix("dreamshaper")
        }
        for segmento in id.split(whereSeparator: { $0 == "/" || $0 == ":" }).map(String.init) {
            if coincide(LogoProveedor.normalizar(segmento)) { return true }
            for token in segmento.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) {
                if coincide(LogoProveedor.normalizar(token)) { return true }
                let letras = String(token.prefix { $0.isLetter })
                if coincide(LogoProveedor.normalizar(letras)) { return true }
            }
        }
        return false
    }

    @Test("kimi y yi están en monocromos para verse en modo claro; opacos tienen placa coherente")
    func contrasteClaroYPlacas() {
        #expect(LogoProveedor.monocromos.contains("kimi"))
        #expect(LogoProveedor.monocromos.contains("yi"))
        #expect(LogoProveedor.monocromos.contains("llamacpp"))
        #expect(!LogoProveedor.monocromos.contains("thinkingmachines"))
        #expect(LogoProveedor.placa(paraArchivo: "mlx") == .clara)
        #expect(LogoProveedor.placa(paraArchivo: "fastvideo") == .clara)
        #expect(LogoProveedor.placa(paraArchivo: "megakernel") == .clara)
        #expect(LogoProveedor.placa(paraArchivo: "speridlabs") == .neutra)
        #expect(LogoProveedor.placa(paraArchivo: "acestep") == .neutra)
        #expect(LogoProveedor.placa(paraArchivo: "claude") == .ninguna)
    }

    @Test("Ningún logo se pierde en oscuro: o se ve por sí solo o lleva placa")
    func visiblesEnOscuro() throws {
        for archivo in LogoProveedor.archivosOficiales where !LogoProveedor.monocromos.contains(archivo) {
            let ruta = Self.carpetaLogos.appendingPathComponent("\(archivo).png")
            let imagen = try #require(NSImage(contentsOf: ruta)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let placa = LogoProveedor.placa(paraArchivo: archivo)
            let visto = try Self.parteVisible(imagen)
            if placa.visible(oscuro: true) == .ninguna {
                #expect(visto >= 0.1, "\(archivo) no se ve en oscuro")
            }
            if placa == .claraEnOscuro {
                #expect(visto < 0.1, "\(archivo) se ve sin placa")
                #expect(placa.visible(oscuro: false) == .ninguna)
            }
        }
    }

    @Test("Ningún logo se pierde en claro: o se ve por sí solo o lleva placa oscura")
    func visiblesEnClaro() throws {
        for archivo in LogoProveedor.archivosOficiales where !LogoProveedor.monocromos.contains(archivo) {
            let ruta = Self.carpetaLogos.appendingPathComponent("\(archivo).png")
            let imagen = try #require(NSImage(contentsOf: ruta)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            if LogoProveedor.placa(paraArchivo: archivo).visible(oscuro: false) == .ninguna {
                #expect(try Self.parteVisible(imagen, enClaro: true) >= 0.1, "\(archivo) no se ve en claro")
            }
        }
        #expect(LogoProveedor.placa(paraArchivo: "comfyui").visible(oscuro: false) == .oscura)
        #expect(LogoProveedor.placa(paraArchivo: "comfyui").visible(oscuro: true) == .ninguna)
    }

    /// Parte de los puntos dibujados que llega a 3:1 sobre un fondo casi negro o, `enClaro`, a 2:1 sobre blanco.
    private static func parteVisible(_ imagen: CGImage, enClaro: Bool = false) throws -> Double {
        let lado = 64
        var puntos = [UInt8](repeating: 0, count: lado * lado * 4)
        let espacio = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try puntos.withUnsafeMutableBytes { memoria in
            let lienzo = try #require(CGContext(data: memoria.baseAddress, width: lado, height: lado, bitsPerComponent: 8,
                                                bytesPerRow: lado * 4, space: espacio,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            lienzo.draw(imagen, in: CGRect(x: 0, y: 0, width: lado, height: lado))
        }
        func lineal(_ valor: UInt8, _ alfa: UInt8) -> Double {
            let c = min(1, Double(valor) / Double(alfa))
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        var dibujados = 0.0, visibles = 0.0
        for i in stride(from: 0, to: puntos.count, by: 4) where puntos[i + 3] > 128 {
            let a = puntos[i + 3]
            let luz = 0.2126 * lineal(puntos[i], a) + 0.7152 * lineal(puntos[i + 1], a) + 0.0722 * lineal(puntos[i + 2], a)
            dibujados += 1
            if enClaro ? 1.05 / (luz + 0.05) >= 2 : (luz + 0.05) / (0.012 + 0.05) >= 3 { visibles += 1 }
        }
        return dibujados == 0 ? 0 : visibles / dibujados
    }

    @Test("Cada archivo oficial es un PNG válido entre 128 y 256 px y ≤ 100 KB")
    func imagenesValidas() throws {
        for archivo in LogoProveedor.archivosOficiales {
            let ruta = Self.carpetaLogos.appendingPathComponent("\(archivo).png")
            let attrs = try FileManager.default.attributesOfItem(atPath: ruta.path)
            let bytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
            #expect(bytes > 0 && bytes <= 100_000,
                    "\(archivo).png pesa \(bytes) B (> 100 KB)")
            let imagen = try #require(NSImage(contentsOf: ruta), "No carga \(archivo)")
            let cg = try #require(imagen.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                  "Sin CGImage en \(archivo)")
            #expect(cg.width >= 128 && cg.height >= 128,
                    "\(archivo) mide \(cg.width)×\(cg.height) (< 128 px)")
            #expect(cg.width <= 256 && cg.height <= 256,
                    "\(archivo) mide \(cg.width)×\(cg.height) (> 256 px)")
        }
    }

    @Test("Inventario, tarjeta, ficha, servicios y motores pintan el logo oficial")
    func vistasConLogo() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        for relativa in ["VistaInventario.swift", "TarjetaModelo.swift"] {
            let codigo = try String(contentsOf: raiz.appendingPathComponent(relativa), encoding: .utf8)
            #expect(codigo.contains("IconoModelo(id: fila.modelo.id"))
            #expect(codigo.contains("nombre: fila.modelo.nombre"), "\(relativa) no pasa el nombre")
        }
        let ficha = try String(contentsOf: raiz.appendingPathComponent("FichaModelo.swift"), encoding: .utf8)
        #expect(ficha.contains("CabeceraFicha(id: modelo.id, nombre: visible.nombre"))
        let cabeceraFicha = try String(
            contentsOf: raiz.appendingPathComponent("Visual/TarjetaFicha.swift"), encoding: .utf8)
        #expect(cabeceraFicha.contains("IconoModelo(id: id, tamano: enVentana ? 56 : 44, nombre: nombre)"))
        let motores = try String(contentsOf: raiz.appendingPathComponent("VistaMotores+Inventario.swift"), encoding: .utf8)
        #expect(motores.contains("IconoMotor(id: fila.id"))
        let servicios = try String(contentsOf: raiz.appendingPathComponent("VistaServicios.swift"), encoding: .utf8)
        #expect(servicios.contains("IconoMotor(id: motor.id"))
        let piezas = try String(
            contentsOf: raiz.appendingPathComponent("Visual/PiezasComunes.swift"), encoding: .utf8)
        #expect(piezas.contains("LogoProveedor.archivo(para:"))
        #expect(piezas.contains("LogoProveedor.archivo(paraMotor:"))
    }

    @Test("LICENCIAS.md documenta cada uno de los archivos oficiales")
    func licenciasDocumentadas() throws {
        let texto = try String(
            contentsOf: Self.carpetaLogos.appendingPathComponent("LICENCIAS.md"), encoding: .utf8)
        for archivo in LogoProveedor.archivosOficiales {
            #expect(texto.contains("`\(archivo).png`"), "LICENCIAS.md no cita \(archivo).png")
        }
        #expect(texto.contains("lobe-icons"))
        #expect(texto.contains("MIT"))
    }
}
