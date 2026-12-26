import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Idiomas de la zona 02d", .estadoDePruebaPropio)
nonisolated struct IdiomasZona02dTests {
    private var raizApp: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Todas las claves de la zona 02d están traducidas y conservan los marcadores")
    func catalogoCompletoYMismosMarcadores() throws {
        let cadenas = try catálogo()
        #expect(cadenas.count >= 1)
        for (clave, muestra) in cadenas {
            let localizaciones = try #require(muestra["localizations"] as? [String: [String: Any]],
                                               "\(clave) sin localizaciones")
            let es = try #require(localizaciones["es"]?["stringUnit"] as? [String: Any], "\(clave) sin es")
            let esValor = try #require(es["value"] as? String)
            #expect(es["state"] as? String == "translated", "\(clave) en es sin traducir")
            #expect(!esValor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(clave) en es vacía")
            let marcadoresES = marcadores(esValor)
            for codigo in ["en", "zh-Hans"] {
                let unidad = try #require(localizaciones[codigo]?["stringUnit"] as? [String: Any],
                                          "\(clave) sin \(codigo)")
                #expect(unidad["state"] as? String == "translated", "\(clave) en \(codigo) sin traducir")
                let valor = try #require(unidad["value"] as? String)
                #expect(!valor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        "\(clave) en \(codigo) vacía")
                #expect(marcadores(valor) == marcadoresES,
                        "\(clave): los marcadores de \(codigo) no coinciden con es")
            }
        }
    }

    @Test("Cada clave que usa la zona 02d existe en su catálogo")
    func clavesUsadasExisten() throws {
        let cadenas = try catálogo()
        let carpeta = raizApp.appending(path: "Sources/GestorModelos")
        let enumerador = try #require(FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: nil))
        var usadas: Set<String> = []
        for case let url as URL in enumerador where url.pathExtension == "swift" {
            let fuente = try String(contentsOf: url, encoding: .utf8)
            usadas.formUnion(clavesEnLlamadas(fuente))
        }
        #expect(!usadas.isEmpty)
        let faltan = usadas.filter { cadenas[$0] == nil }.sorted()
        #expect(faltan.isEmpty, "claves usadas sin catálogo: \(faltan.joined(separator: ", "))")
    }

    @Test("Toda clave del catálogo se usa en el código de la zona")
    func clavesDelCatalogoTienenUso() throws {
        let cadenas = try catálogo()
        let carpeta = raizApp.appending(path: "Sources/GestorModelos")
        let enumerador = try #require(FileManager.default.enumerator(at: carpeta, includingPropertiesForKeys: nil))
        var fuentes: [String] = []
        for case let url as URL in enumerador where url.pathExtension == "swift" {
            let fuente = try String(contentsOf: url, encoding: .utf8)
            if fuente.contains("TextosZona02d") { fuentes.append(fuente) }
        }
        let todas = fuentes.joined(separator: "\n")
        let sinUso = cadenas.keys.filter { !todas.contains("\"\($0)\"") }.sorted()
        #expect(sinUso.isEmpty, "claves del catálogo sin uso: \(sinUso.joined(separator: ", "))")
    }

    @MainActor
    @Test("Los clasificadores de estado, perfil y modalidad traducen igual en es, en y zh-Hans")
    func clasificadoresDeEstadosYPerfilesEnLosIdiomas() {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }
        let estados = ["aceptado", "ejecutando", "completado", "fallido", "cancelando", "cancelado", "error"]
        let estadosCapacidad = ["aceptado", "ejecutando", "completado", "fallido", "cancelado", "cancelando"]
        let fuentes: [String?] = ["medido", "medido en un contexto", "estimado", "estimado con una medida previa", nil]
        let modalidades: [String?] = ["audio_voz", "3d", "texto", "imagen", "video", "musica", "embeddings", "decision", nil]
        let casos: [(SeleccionIdiomaApp, [String])] = [
            (.espanol, ["Aceptado", "Ejecutando", "Completado", "Fallido", "Cancelando", "Cancelado", "Error",
                        "Aceptado", "Ejecutando", "Completado", "Fallido", "Cancelando…", "Cancelado", "Error",
                        "aceptado", "en curso", "completado", "fallido", "cancelado", "cancelando",
                        "Medido", "Medido en un contexto", "Estimado", "Estimado con una medida previa", "Desconocido",
                        "Rápido", "Completo",
                        "Voz", "3D", "Texto", "Imagen", "Vídeo", "Música", "Búsqueda por significado", "Decisión", "Sin modalidad"]),
            (.ingles, ["Accepted", "Running", "Completed", "Failed", "Canceling", "Canceled", "Error",
                       "Accepted", "Running", "Completed", "Failed", "Canceling…", "Canceled", "Error",
                       "accepted", "in progress", "completed", "failed", "canceled", "canceling",
                       "Measured", "Measured at one context", "Estimated", "Estimated from a prior measurement", "Unknown",
                       "Quick", "Full",
                       "Voice", "3D", "Text", "Image", "Video", "Music", "Semantic search", "Decision", "No modality"]),
            (.chinoSimplificado, ["已接受", "正在运行", "已完成", "失败", "正在取消", "已取消", "错误",
                                  "已接受", "正在运行", "已完成", "失败", "正在取消…", "已取消", "错误",
                                  "已接受", "进行中", "已完成", "失败", "已取消", "取消中",
                                  "已测量", "在单一上下文测量", "估算", "基于先前测量估算", "未知",
                                  "快速", "完整",
                                  "语音", "3D", "文本", "图像", "视频", "音乐", "语义搜索", "决策", "无模态"]),
        ]
        for (seleccion, esperadas) in casos {
            idioma.seleccion = seleccion
            let realesEstados: [String] = estados.map { VistaBenchmarks.estadoLegible($0) }
            let realesTrabajo: [String] = estados.map { VistaRecomendados.estadoTrabajoLegible($0) }
            let realesCapacidad: [String] = estadosCapacidad.map { PresentacionCapacidadGeneracion.estado($0) }
            let realesFuentes: [String] = fuentes.map { PresentacionCapacidadGeneracion.fuente($0) }
            let realesPerfiles: [String] = [VistaBenchmarks.perfilLegible("rapido"), VistaBenchmarks.perfilLegible("completo")]
            let realesModalidades: [String] = modalidades.map { VistaBenchmarks.modalidadLegible($0) }
            let reales = realesEstados + realesTrabajo + realesCapacidad + realesFuentes + realesPerfiles + realesModalidades
            #expect(reales == esperadas)
        }
        idioma.seleccion = .ingles
        #expect(VistaBenchmarks.estadoLegible("personalizado") == "personalizado")
        #expect(VistaRecomendados.estadoTrabajoLegible("personalizado") == "personalizado")
        #expect(PresentacionCapacidadGeneracion.estado("personalizado") == "personalizado")
        #expect(PresentacionCapacidadGeneracion.fuente("personalizado") == "personalizado")
        #expect(VistaBenchmarks.perfilLegible("personalizado") == "personalizado")
        #expect(VistaBenchmarks.modalidadLegible("personalizado") == "personalizado")
    }

    @MainActor
    @Test("Ámbitos, tipos, motores y pruebas pesadas clasifican igual en es, en y zh-Hans")
    func ambitosTiposYClasificacionesEnLosIdiomas() {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }
        let tipos = ["duplicado", "sin_uso", "descarga_a_medias", "anterior_actualizacion", "revision_antigua",
                     "blob_sin_repo", "carpeta_vacia", "huerfano_carpeta", "capas_sin_manifiesto"]
        let brutos = ["en_curso", "ejecutando", "completado", "medido", "pendiente", "", "aplazado",
                      "cancelado", "cancelando", "fallido", "error", "timeout", "crash", "rechazada",
                      "sin firma", "sin componentes", "sin modelo", "sin salida", "descartado", "otro"]
        let clasificados: [EstadoPruebaPesada] = [.enCurso, .enCurso, .completado, .medido, .pendiente, .pendiente,
                                                  .aplazado, .cancelado, .cancelado, .fallido, .fallido, .fallido,
                                                  .fallido, .fallido, .fallido, .fallido, .fallido, .fallido,
                                                  .descartado, .otro]
        let titulosPesadas: [EstadoPruebaPesada] = [.enCurso, .completado, .medido, .pendiente, .aplazado,
                                                    .cancelado, .fallido, .descartado, .otro]
        let motores = ["integrado", "probando", "propuesto", "no_compatible", "cuarentena", "retirado", "otro"]
        let casos: [(SeleccionIdiomaApp, [String])] = [
            (.espanol, [
                "Catálogo", "Modelos detectados en disco", "Fichas de modelos consultadas",
                "modelos publicados en el catálogo de Brida",
                "modelos que el inventario da por instalados en este equipo",
                "propuestas de modelos calculadas para este Mac",
                "la cola de descargas y el estado de cada trabajo",
                "el registro de operaciones del equipo",
                "archivos de modelo que el servicio encontró en este Mac",
                "fichas de modelo que ya se abrieron en la app",
                "Modelos detectados", "Fichas consultadas", "Catálogo",
                "Archivos repetidos", "Sin uso", "Descargas a medias", "Versión anterior", "Versión anterior",
                "Archivos que ya no usa ningún modelo", "Carpetas vacías", "Carpetas que ningún modelo usa", "Restos de modelos de Ollama ya borrados",
                "Generación 3D", "Conversión de voz", "Generación de audio", "Imagen acelerada",
                "En curso", "Completado", "Medido", "Pendiente", "Aplazado", "Cancelado", "Fallido",
                "Descartado", "Sin confirmar",
                "Integrado", "En prueba", "Pendiente de prueba", "No compatible",
                "En cuarentena", "Retirado", "otro",
            ]),
            (.ingles, [
                "Catalog", "Models detected on disk", "Viewed model details",
                "models published in the Brida catalog",
                "models that inventory reports as installed on this Mac",
                "model suggestions calculated for this Mac",
                "the download queue and the status of each job",
                "the operation log of this Mac",
                "model files that the service found on this Mac",
                "model details already opened in the app",
                "Detected models", "Viewed details", "Catalog",
                "Duplicate files", "Unused", "Half-finished downloads", "Previous version", "Previous version",
                "Files no model uses anymore", "Empty folders", "Folders no model uses", "Leftovers of deleted Ollama models",
                "3D generation", "Voice conversion", "Audio generation", "Accelerated image",
                "In progress", "Completed", "Measured", "Pending", "Postponed", "Canceled", "Failed",
                "Discarded", "Unconfirmed",
                "Integrated", "Testing", "Awaiting test", "Not compatible",
                "Quarantined", "Removed", "otro",
            ]),
            (.chinoSimplificado, [
                "目录", "磁盘上检测到的模型", "已查看的模型详情",
                "Brida 目录中发布的模型",
                "清单中报告为这台 Mac 已安装的模型",
                "为这台 Mac 计算的模型建议",
                "下载队列以及每个任务的状态",
                "这台 Mac 的操作日志",
                "服务在这台 Mac 上找到的模型文件",
                "已在应用中打开的模型详情",
                "检测到的模型", "已查看的详情", "目录",
                "重复文件", "未使用", "未完成的下载", "上一个版本", "上一个版本",
                "已无模型使用的文件", "空文件夹", "没有模型使用的文件夹", "已删除 Ollama 模型的残留",
                "3D 生成", "变声", "音频生成", "加速图像",
                "进行中", "已完成", "已测量", "待处理", "已推迟", "已取消", "失败",
                "已放弃", "未确认",
                "已集成", "测试中", "待测试", "不兼容",
                "已隔离", "已移除", "otro",
            ]),
        ]
        for (seleccion, esperadas) in casos {
            idioma.seleccion = seleccion
            let realesAmbitos: [String] = [
                PresentacionAmbito.nombre("catalogo"), PresentacionAmbito.nombre("detectados"),
                PresentacionAmbito.nombre("fichas"), PresentacionAmbito.ayuda("catalogo"),
                PresentacionAmbito.ayuda("inventario"), PresentacionAmbito.ayuda("recomendaciones"),
                PresentacionAmbito.ayuda("descargas"), PresentacionAmbito.ayuda("actividad"),
                PresentacionAmbito.ayuda("detectados"), PresentacionAmbito.ayuda("fichas"),
                PresentacionAmbito.nombreMenu("detectados"), PresentacionAmbito.nombreMenu("fichas"),
                PresentacionAmbito.nombreMenu("catalogo"),
            ]
            let realesTipos: [String] = tipos.map { EscalaTipoLimpieza.etiqueta($0) }
            let realesMotoresEstudio: [String] = [
                NombreMotorEstudio.visible("idol-sdk"), NombreMotorEstudio.visible("seed-vc"),
                NombreMotorEstudio.visible("mlx-audio"), NombreMotorEstudio.visible("mflux"),
            ]
            let realesTitulos: [String] = titulosPesadas.map { $0.titulo }
            let realesIntegrados: [String] = motores.map { estadoMotor in
                PanelMotoresIntegrados.estado(motorIntegrado(estado: estadoMotor)).texto
            }
            let reales = realesAmbitos + realesTipos + realesMotoresEstudio + realesTitulos + realesIntegrados
            #expect(reales == esperadas)
        }
        for seleccion in [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado] {
            idioma.seleccion = seleccion
            #expect(brutos.map { EstadoPruebaPesada.clasificar($0) } == clasificados)
            #expect(tonoLegible(VistaBenchmarks.tono("completado")) == "activo")
            #expect(tonoLegible(VistaBenchmarks.tono("fallido")) == "error")
            #expect(tonoLegible(VistaBenchmarks.tono("error")) == "error")
            #expect(tonoLegible(VistaBenchmarks.tono("cancelado")) == "desconocido")
            #expect(tonoLegible(VistaBenchmarks.tono("desconocido")) == "trabajando")
            let tonosMotores: [String] = motores.map { estadoMotor in
                tonoLegible(PanelMotoresIntegrados.estado(motorIntegrado(estado: estadoMotor)).tono)
            }
            #expect(tonosMotores == ["activo", "trabajando", "desconocido", "bloqueado", "bloqueado", "desconocido", "desconocido"])
        }
        idioma.seleccion = .espanol
        let porConfirmar = MotorIntegrado(id: "m", nombre: "Motor", repo: nil, enlace: nil, estado: "propuesto",
                                          causa: nil, version: nil, licencia: nil, verificacion: nil,
                                          sha256: nil, prueba: nil, retirable: false,
                                          confirmacion: MotorIntegrado.Pendiente(requerida: true, huella: "huella"))
        #expect(PanelMotoresIntegrados.estado(porConfirmar).texto == "Por confirmar")
        #expect(tonoLegible(PanelMotoresIntegrados.estado(porConfirmar).tono) == "desconocido")
        #expect(PresentacionAmbito.ayuda("otro") == TextosZona02d.t("semantica.datos-locales", "otro"))
        #expect(EstadoPruebaPesada.clasificar("personalizado") == .otro)
    }

    @MainActor
    @Test("Motivos, medidas y notas del backend se leen en el idioma activo")
    func motivosYMedidasDelBackendEnLosIdiomas() throws {
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(), activar: true)
        defer { idioma.seleccion = .sistema }
        let ejecucion = try JSONDecoder().decode(EjecucionBenchmark.self, from: Data("""
        {"job_id":"trabajo-uno","estado":"completado","modelo":"modelo","motor":"motor",
         "medidas_pedidas":["memoria","decode"],"medidas_registradas":["memoria"],
         "resultado":{"memoria_gib":8.5},"error":null}
        """.utf8))
        let casos: [(SeleccionIdiomaApp, [String])] = [
            (.espanol, ["primera respuesta, lectura del texto, generación, memoria", "Sin medidas",
                        "caché: fría, caliente e incremental", "memoria base", "máximo",
                        "(velocidad estimada como modelo denso)"]),
            (.ingles, ["first response, text reading, generation, memory", "No measurements",
                       "cache: cold, warm and incremental", "base memory", "maximum",
                       "(estimated speed as a dense model)"]),
            (.chinoSimplificado, ["首次响应, 提示词读取, 生成, 内存", "无测量项",
                                  "缓存：冷、热和增量", "基础内存", "最大值",
                                  "（按稠密模型估算的速度）"]),
        ]
        let motivoCrudo = "no cabe ni con 32768 tokens: 421,8 GB + wired base 4,3 > techo 104 GB"
        let falta = try JSONDecoder().decode(MemoriaQueFalta.self, from: Data(#"{"contexto":32768,"necesita_gib":421.8,"tope_gib":104}"#.utf8))
        for (seleccion, esperadas) in casos {
            idioma.seleccion = seleccion
            let reales = [
                VistaBenchmarks.medidasLegibles(["ttft", "prefill", "decode", "memoria"]),
                VistaBenchmarks.medidasLegibles([]),
                VistaBenchmarks.notaCacheLegible("mixta"),
                VistaRecomendados.motivoLegible("wired base"),
                VistaRecomendados.motivoLegible("techo"),
                VistaRecomendados.motivoLegible("(sin configuración: velocidad calculada suponiendo un modelo denso)"),
            ]
            #expect(reales == esperadas)
            // La clave de la métrica es la del backend («memoria»), no el texto traducido del catálogo.
            #expect(VistaBenchmarks.valorMetricas(ejecucion, clave: "memoria") == FormatoNumeros.gib(8.5))
            #expect(VistaBenchmarks.valorMetricas(ejecucion, clave: "decode") == TextosZona02d.t("motores.benchmarks.no-medido"))
            let descarte = VistaRecomendados.descarteLegible(motivoCrudo, falta: falta)
            let esperado = TextosZona02d.t("recomendados.descarte-necesita",
                                           FormatoNumeros.gib(421.8), FormatoNumeros.contexto(32768),
                                           FormatoNumeros.gib(104.0))
            #expect(descarte == esperado)
            #expect(descarte != motivoCrudo)
            #expect(VistaRecomendados.descarteLegible(motivoCrudo, falta: nil) == TextosZona02d.t("ficha-catalogo.no-cabe"))
        }
        idioma.seleccion = .ingles
        #expect(VistaBenchmarks.medidasLegibles(["desconocida"]) == "desconocida")
        #expect(VistaBenchmarks.notaCacheLegible("otra nota") == "otra nota")
        #expect(VistaRecomendados.motivoLegible("sin cambios") == "sin cambios")
        #expect(VistaRecomendados.descarteLegible("sin forma conocida", falta: nil) == "sin forma conocida")
    }

    private func motorIntegrado(estado: String) -> MotorIntegrado {
        MotorIntegrado(id: "m", nombre: "Motor", repo: nil, enlace: nil, estado: estado,
                       causa: nil, version: nil, licencia: nil, verificacion: nil,
                       sha256: nil, prueba: nil, retirable: false, confirmacion: nil)
    }

    @MainActor
    private func tonoLegible(_ tono: InsigniaBrida.Tono) -> String {
        switch tono {
        case .activo: return "activo"
        case .trabajando: return "trabajando"
        case .error: return "error"
        case .bloqueado: return "bloqueado"
        case .desconocido: return "desconocido"
        case .neutro: return "neutro"
        case .prueba: return "prueba"
        case .aviso: return "aviso"
        case .novedad: return "novedad"
        case .pausa: return "pausa"
        }
    }

    private func catálogo() throws -> [String: [String: Any]] {
        let datos = try Data(contentsOf: raizApp.appending(path: "Sources/GestorModelos/Resources/IdiomasZona02d.xcstrings"))
        let raiz = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(raiz["sourceLanguage"] as? String == "es")
        return try #require(raiz["strings"] as? [String: [String: Any]])
    }

    /// Claves que aparecen como literales dentro de `TextosZona02d.t(...)` o `.cantidad(...)`.
    private func clavesEnLlamadas(_ fuente: String) -> Set<String> {
        var claves: Set<String> = []
        for marca in ["TextosZona02d.t(", "TextosZona02d.cantidad("] {
            var busca = fuente.startIndex..<fuente.endIndex
            while let rango = fuente.range(of: marca, range: busca) {
                var i = rango.upperBound
                var nivel = 1
                var enCadena = false
                var escapado = false
                var argumento = ""
                while i < fuente.endIndex, nivel > 0 {
                    let c = fuente[i]
                    if enCadena {
                        if escapado { escapado = false }
                        else if c == "\\" { escapado = true }
                        else if c == "\"" { enCadena = false }
                        argumento.append(c)
                    } else if c == "\"" {
                        enCadena = true
                        argumento.append(c)
                    } else if c == "(" {
                        nivel += 1
                        argumento.append(c)
                    } else if c == ")" {
                        nivel -= 1
                        if nivel > 0 { argumento.append(c) }
                    } else {
                        argumento.append(c)
                    }
                    i = fuente.index(after: i)
                }
                // Un argumento puede pedir a su vez un texto de otra zona.
                argumento.replace(/TextosZona02[a-ce]\.\w+\("[^"]*"/, with: "")
                let regex = try! NSRegularExpression(pattern: #""([^"\\]+)""#)
                let rangoArgumento = NSRange(argumento.startIndex..., in: argumento)
                for coincidencia in regex.matches(in: argumento, range: rangoArgumento) {
                    guard let r = Range(coincidencia.range(at: 1), in: argumento) else { continue }
                    let valor = String(argumento[r])
                    if valor.contains("."),
                       valor.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "." || $0 == "-" }) {
                        claves.insert(valor)
                    }
                }
                busca = i..<fuente.endIndex
            }
        }
        return claves
    }

    /// Marcadores de formato (%@, %lld, %1$@, %.1f…) normalizados por posición de argumento,
    /// para aceptar el reordenamiento natural de otros idiomas sin omitir ni cambiar tipos.
    private func marcadores(_ texto: String) -> [String] {
        var resultado: [(Int, String)] = []
        var siguiente = 1
        var i = texto.startIndex
        while i < texto.endIndex {
            guard texto[i] == "%" else { i = texto.index(after: i); continue }
            let siguienteIndice = texto.index(after: i)
            guard siguienteIndice < texto.endIndex else { break }
            if texto[siguienteIndice] == "%" {
                i = texto.index(after: siguienteIndice)
                continue
            }
            var j = siguienteIndice
            while j < texto.endIndex, texto[j].isASCII, texto[j].isNumber {
                j = texto.index(after: j)
            }
            let posicion: Int
            var inicioTipo = siguienteIndice
            if j > siguienteIndice, j < texto.endIndex, texto[j] == "$", let numero = Int(texto[siguienteIndice..<j]) {
                posicion = numero
                inicioTipo = texto.index(after: j)
                j = inicioTipo
            } else {
                posicion = siguiente
                siguiente += 1
                j = inicioTipo
            }
            while j < texto.endIndex, "0123456789.-+ #'".contains(texto[j]) {
                j = texto.index(after: j)
            }
            if j < texto.endIndex, "@dfFuxXseEgG".contains(texto[j]) {
                let fin = texto.index(after: j)
                resultado.append((posicion, String(texto[inicioTipo..<fin])))
                i = fin
            } else {
                i = siguienteIndice
            }
        }
        return resultado.sorted { $0.0 < $1.0 }.map { "%\($0.0)$\($0.1)" }
    }
}
