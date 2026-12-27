//
//  ImportarExportarBrida.swift — documentos versionados
//
//  Tipos cerrados y planos: lo que se exporta se construye solo a partir de
//  campos permitidos (nunca desde un diccionario arbitrario del sistema). Los
//  secretos, las rutas del usuario y el contenido del prompt no tienen clave
//  en el esquema, así que no pueden viajar. La importación valida versión y
//  forma antes de devolver nada: un JSON corrupto no produce efectos.
//

import Foundation
import Darwin

/// Preferencias exportables. Los atajos son los de la app (fijos), por eso se
/// guardan como pares clave → descripción legible, nunca como código arbitrario.
public struct PreferenciasExportadas: Codable, Sendable, Equatable {
    public var tema: String
    public var icono: String
    public var tamanoTexto: String
    public var fondo: String
    public var estiloFondo: String
    /// Tema y piezas. Las copias anteriores solo llevan `tema` y `estiloFondo`.
    public var aspecto: AspectoBrida?
    public var estilosGuardados: [EstiloGuardado]?
    public var iconoConEstilo: Bool?
    /// Icono de la colección elegido; ausente en copias anteriores.
    public var iconoColeccion: String?
    public var atajos: [String: String]
    public var filtrosHF: FiltrosGuardados?
    public var filtrosCivitai: FiltrosGuardados?

    public init(tema: String = "brida", icono: String = "brida", tamanoTexto: String = "estandar",
                fondo: String = "animado", estiloFondo: String = "ondas",
                aspecto: AspectoBrida? = nil, estilosGuardados: [EstiloGuardado]? = nil,
                iconoConEstilo: Bool? = nil, iconoColeccion: String? = nil,
                atajos: [String: String] = AtajosBridaExportados.todos,
                filtrosHF: FiltrosGuardados? = nil, filtrosCivitai: FiltrosGuardados? = nil) {
        self.tema = tema
        self.icono = icono
        self.tamanoTexto = tamanoTexto
        self.fondo = fondo
        self.estiloFondo = estiloFondo
        self.aspecto = aspecto
        self.estilosGuardados = estilosGuardados
        self.iconoConEstilo = iconoConEstilo
        self.iconoColeccion = iconoColeccion
        self.atajos = atajos
        self.filtrosHF = filtrosHF
        self.filtrosCivitai = filtrosCivitai
    }
}

/// Atajos fijos de la aplicación, documentados en el archivo exportado.
public enum AtajosBridaExportados {
    public static let todos: [String: String] = [
        "seccion": "⌘1 … ⌘9",
        "buscar": "⌘K",
        "columnas": "⌘0",
        "actualizar": "⌘R",
        "ajustes": "⌘,",
    ]
}

/// Una entrada del manifiesto: solo identidad y procedencia técnica.
public struct ModeloManifiesto: Codable, Sendable, Equatable {
    public var origen: String
    public var id: String
    public var revision: String?
    public var hash: String?
    public var motor: String?
    public var archivo: String?

    public init(origen: String, id: String, revision: String? = nil,
                hash: String? = nil, motor: String? = nil, archivo: String? = nil) {
        self.origen = origen
        self.id = id
        self.revision = revision
        self.hash = hash
        self.motor = motor
        self.archivo = archivo
    }
}

/// Modelo del inventario cuyo proveedor no se pudo determinar. Se conserva la
/// explicación del backend para que una importación no lo presente como modelo
/// descargable ni pierda el motivo.
public struct ModeloSinOrigenManifiesto: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var nombre: String?
    public var motivo: String

    public init(id: String, nombre: String? = nil, motivo: String) {
        self.id = id
        self.nombre = nombre
        self.motivo = motivo
    }
}

/// Documento exportado por Brida. `version` se comprueba al importar:
/// - v1: preferencias, manifiesto de modelos y favoritos.
/// - v2: copia completa verificable con SHA-256 por sección y total.
/// - v3: las carpetas de conversaciones entran en la huella; paquete selectivo.
/// - v4: las conversaciones llevan todo lo que tienen y los perfiles son los del servicio. Una Brida anterior la rechaza por
///   su versión: si se la tomara por v3, no cuadraría la huella y diría que está dañada.
/// - v5: lleva las categorías de X. Solo la tiene la copia que las trae; las demás siguen siendo v4.
/// - v6: lleva las imágenes pegadas en el chat. También solo la que las trae.
public struct DocumentoBrida: Codable, Sendable, Equatable {
    public static let version = 1
    public static let versionCompletaAnterior = 2
    public static let versionConCarpetas = 3
    public static let versionConPerfiles = 4
    public static let versionCompleta = 4
    public static let versionConCategoriasX = 5
    public static let versionConImagenes = 6
    public static let tipo = "brida-exportacion"
    /// Lo que se puede volver a leer. Quien escribe una copia lo comprueba antes: una que no se puede restaurar no sirve.
    public static let longitudMaxima = 256 * 1024 * 1024
    public static let maximoElementos = 10_000
    static let maximoConversaciones = 100_000

    public var tipo: String
    public var version: Int
    public var generado: String
    public var preferencias: PreferenciasExportadas
    public var manifiesto: [ModeloManifiesto]
    public var favoritos: EstadoFavoritos?
    public var sinOrigen: [ModeloSinOrigenManifiesto]?
    // Esquema v2: campos opcionales en v1, presentes y verificados con SHA-256 en v2.
    public var ajustesExtendidos: AjustesExtendidosExportados?
    public var conversaciones: [ConversacionRespaldoBrida]?
    public var carpetasConversaciones: [CarpetaConversacionesRespaldoBrida]?
    /// Las imágenes pegadas en esas conversaciones. Ausentes si no hay ninguna.
    public var imagenesConversaciones: [ImagenPegadaRespaldo]?
    public var coleccionesX: [ElementoX]?
    /// Las categorías de lo guardado en X. Ausentes si la persona no ha cambiado las de serie.
    public var categoriasX: [CategoriaX]?
    public var perfilesInferencia: [PerfilInferenciaRespaldo]?
    public var recetasModelos: [RecetaModeloRespaldo]?
    public var cuentasReferencia: [CuentaReferenciaRespaldo]?
    /// Memoria explícita y personas del Asistente. Ausentes en copias anteriores.
    public var memoriaAsistente: [HechoAsistente]?
    public var personasAsistente: [PersonaAsistente]?
    public var integridad: IntegridadRespaldoBrida?
    /// Metadatos del paquete selectivo. Su ausencia significa «copia completa v3».
    public var paquete: PaqueteCopiaBrida?
    /// Cuántos perfiles guardados no se entienden y no han podido entrar. No se escribe aquí: lo cuenta el paquete.
    public var perfilesIlegibles = 0
    /// Cuántas imágenes pegadas no han cabido. Lo cuenta también el paquete.
    public var imagenesFuera = 0

    public enum CodingKeys: String, CodingKey {
        case tipo, version, generado, preferencias, manifiesto, favoritos, conversaciones, integridad
        case carpetasConversaciones = "carpetas_conversaciones"
        case imagenesConversaciones = "imagenes_conversaciones"
        case sinOrigen = "sin_origen"
        case ajustesExtendidos = "ajustes_extendidos"
        case coleccionesX = "colecciones_x"
        case categoriasX = "categorias_x"
        case perfilesInferencia = "perfiles_inferencia"
        case recetasModelos = "recetas_modelos"
        case cuentasReferencia = "cuentas_referencia"
        case memoriaAsistente = "memoria_asistente"
        case personasAsistente = "personas_asistente"
        case paquete
    }

    public init(tipo: String = Self.tipo, version: Int = Self.version, generado: String = "",
                preferencias: PreferenciasExportadas = PreferenciasExportadas(),
                manifiesto: [ModeloManifiesto] = [], favoritos: EstadoFavoritos? = nil,
                sinOrigen: [ModeloSinOrigenManifiesto]? = nil,
                ajustesExtendidos: AjustesExtendidosExportados? = nil,
                conversaciones: [ConversacionRespaldoBrida]? = nil,
                carpetasConversaciones: [CarpetaConversacionesRespaldoBrida]? = nil,
                coleccionesX: [ElementoX]? = nil,
                categoriasX: [CategoriaX]? = nil,
                perfilesInferencia: [PerfilInferenciaRespaldo]? = nil,
                recetasModelos: [RecetaModeloRespaldo]? = nil,
                cuentasReferencia: [CuentaReferenciaRespaldo]? = nil,
                memoriaAsistente: [HechoAsistente]? = nil,
                personasAsistente: [PersonaAsistente]? = nil,
                integridad: IntegridadRespaldoBrida? = nil,
                paquete: PaqueteCopiaBrida? = nil) {
        self.tipo = tipo
        self.version = version
        self.generado = generado
        self.preferencias = preferencias
        self.manifiesto = manifiesto
        self.favoritos = favoritos
        self.sinOrigen = sinOrigen
        self.ajustesExtendidos = ajustesExtendidos
        self.conversaciones = conversaciones
        self.carpetasConversaciones = carpetasConversaciones
        self.coleccionesX = coleccionesX
        self.categoriasX = categoriasX
        self.perfilesInferencia = perfilesInferencia
        self.recetasModelos = recetasModelos
        self.cuentasReferencia = cuentasReferencia
        self.memoriaAsistente = memoriaAsistente
        self.personasAsistente = personasAsistente
        self.integridad = integridad
        self.paquete = paquete
    }

    /// Indica si el documento incluye alguna sección introducida en el esquema v2.
    public var tieneSeccionesG6: Bool {
        ajustesExtendidos != nil
            || conversaciones != nil
            || carpetasConversaciones != nil
            || imagenesConversaciones != nil
            || coleccionesX != nil
            || categoriasX != nil
            || perfilesInferencia != nil
            || recetasModelos != nil
            || cuentasReferencia != nil
            || memoriaAsistente != nil
            || personasAsistente != nil
            || integridad != nil
            || paquete != nil
    }

    public func codificado() -> Data? {
        try? ExportadorBrida.codificadorCanonico().encode(self)
    }

    /// Alias con el mismo nombre que el resto de instantáneas de la app.
    public func codificada() -> Data? { codificado() }
}

public enum ErrorImportacionBrida: Error, Equatable, Sendable {
    case vacio
    case demasiadoGrande
    case jsonInvalido
    case tipoInvalido
    case versionNoSoportada(Int)
    case esquemaInvalido
    case integridadInvalida(String)
    case destinoInvalido(String)
    case duplicadosEnSeccion(String)

    public var motivo: String {
        switch self {
        case .vacio: return TextosZona02e.t("core.voz.archivo.vacio")
        case .demasiadoGrande: return TextosZona02e.t("core.importar-exportar-brida.archivo-supera-tamano-permitido")
        case .jsonInvalido: return TextosZona02e.t("core.importar-exportar-brida.archivo-no-puede-leer")
        case .tipoInvalido: return TextosZona02e.t("core.importar-exportar-brida.este-archivo-no-es-exportacion-brida")
        case .versionNoSoportada(let version): return TextosZona02e.t("core.importar-exportar-brida.version-archivo-no-es-compatible", version)
        case .esquemaInvalido: return TextosZona02e.t("core.importar-exportar-brida.archivo-no-cumple-esquema-brida")
        case .integridadInvalida(let seccion): return TextosZona02e.t("core.importar-exportar-brida.verificacion-sha-256-fallo-archivo-puede", seccion)
        case .destinoInvalido(let detalle): return detalle
        case .duplicadosEnSeccion(let seccion): return TextosZona02e.t("core.importar-exportar-brida.archivo-contiene-identificadores-repetidos", seccion)
        }
    }
}

/// Construcción y lectura del documento. Nunca interpreta contenido Libre:
/// del exterior solo se aceptan los campos con clave conocida y acotada.
public enum ExportadorBrida {
    /// Lee un diccionario externo (por ejemplo, un archivo del sistema con
    /// secretos) y conserva SOLO las claves permitidas del manifiesto.
    public static func modeloManifiesto(desde objeto: [String: Any]) -> ModeloManifiesto? {
        guard let origen = texto(objeto["origen"], maximo: 16),
              ["hf", "civitai"].contains(origen),
              let id = texto(objeto["id"], maximo: 200), !id.isEmpty else { return nil }
        return ModeloManifiesto(
            origen: origen,
            id: id,
            revision: texto(objeto["revision"], maximo: 200),
            hash: texto(objeto["hash"], maximo: 200),
            motor: texto(objeto["motor"], maximo: 80),
            archivo: texto(objeto["archivo"], maximo: 240)
        )
    }

    /// Conserva solo identidad y explicación; ignora cualquier dato adicional
    /// que pudiera contener la respuesta externa.
    public static func modeloSinOrigen(desde objeto: [String: Any]) -> ModeloSinOrigenManifiesto? {
        guard let id = texto(objeto["id"], maximo: 200), !id.isEmpty,
              let motivo = texto(objeto["motivo"], maximo: 1_000), !motivo.isEmpty else { return nil }
        return ModeloSinOrigenManifiesto(
            id: id,
            nombre: texto(objeto["nombre"], maximo: 200),
            motivo: motivo
        )
    }

    /// Lee un archivo elegido por la persona sin pasar del tamaño permitido y sin
    /// seguir enlaces simbólicos.
    public static func leerSeguro(
        de url: URL, fileManager: FileManager = .default
    ) -> Result<Data, ErrorImportacionBrida> {
        leerSeguro(de: url, despuesDeAbrir: {})
    }

    static func leerSeguro(
        de url: URL, despuesDeAbrir: () -> Void
    ) -> Result<Data, ErrorImportacionBrida> {
        guard url.isFileURL else { return .failure(.esquemaInvalido) }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return .failure(.esquemaInvalido) }
        defer { _ = Darwin.close(descriptor) }

        despuesDeAbrir()

        var informacion = Darwin.stat()
        guard Darwin.fstat(descriptor, &informacion) == 0,
              (informacion.st_mode & S_IFMT) == S_IFREG else {
            return .failure(.esquemaInvalido)
        }
        guard informacion.st_size > 0 else { return .failure(.vacio) }
        guard informacion.st_size <= DocumentoBrida.longitudMaxima else {
            return .failure(.demasiadoGrande)
        }

        let longitud = Int(informacion.st_size)
        var datos = Data(count: longitud)
        let lecturaCompleta = datos.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            var desplazamiento = 0
            while desplazamiento < longitud {
                let leidos = Darwin.read(descriptor, base.advanced(by: desplazamiento), longitud - desplazamiento)
                if leidos == 0 { return false }
                if leidos < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                desplazamiento += leidos
            }
            return true
        }
        guard lecturaCompleta else { return .failure(.jsonInvalido) }
        return .success(datos)
    }

    /// Valida antes de devolver: jamás se aplica un documento corrupto o con SHA-256 inválido.
    public static func importar(_ datos: Data?) -> Result<DocumentoBrida, ErrorImportacionBrida> {
        guard let datos, !datos.isEmpty else { return .failure(.vacio) }
        guard datos.count <= DocumentoBrida.longitudMaxima else { return .failure(.demasiadoGrande) }
        guard let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any],
              let tipo = objeto["tipo"] as? String, tipo == DocumentoBrida.tipo,
              let version = objeto["version"] as? Int else { return .failure(.jsonInvalido) }
        guard (DocumentoBrida.version...DocumentoBrida.versionConImagenes).contains(version) else {
            return .failure(.versionNoSoportada(version))
        }
        guard var documento = try? decodificadorCanonico().decode(DocumentoBrida.self, from: datos),
              documento.tipo == DocumentoBrida.tipo,
              documento.version == version else { return .failure(.esquemaInvalido) }
        guard objeto["manifiesto"] is [Any] else { return .failure(.esquemaInvalido) }
        let brutos = objeto["manifiesto"] as? [[String: Any]] ?? []
        guard brutos.count == documento.manifiesto.count, brutos.count <= DocumentoBrida.maximoElementos else {
            return .failure(.esquemaInvalido)
        }
        documento.manifiesto = brutos.compactMap(modeloManifiesto(desde:))
        guard documento.manifiesto.count == brutos.count else { return .failure(.esquemaInvalido) }
        if let sinOrigenBruto = objeto["sin_origen"] {
            guard let entradas = sinOrigenBruto as? [[String: Any]], entradas.count <= DocumentoBrida.maximoElementos else {
                return .failure(.esquemaInvalido)
            }
            documento.sinOrigen = entradas.compactMap(modeloSinOrigen(desde:))
            guard documento.sinOrigen?.count == entradas.count else { return .failure(.esquemaInvalido) }
        } else {
            documento.sinOrigen = nil
        }
        let atajos = documento.preferencias.atajos
        guard atajos.count <= 16,
              atajos.keys.allSatisfy({ $0.count <= 64 }),
              atajos.values.allSatisfy({ $0.count <= 64 }) else { return .failure(.esquemaInvalido) }

        let clavesG6: Set<String> = [
            "ajustes_extendidos", "conversaciones", "carpetas_conversaciones", "imagenes_conversaciones", "colecciones_x",
            "perfiles_inferencia", "recetas_modelos", "cuentas_referencia", "memoria_asistente",
            "personas_asistente", "integridad", "paquete",
        ]
        if version == DocumentoBrida.version {
            if !Set(objeto.keys).isDisjoint(with: clavesG6) || documento.tieneSeccionesG6 {
                return .failure(.integridadInvalida(TextosZona02e.t("core.importar-exportar-brida.documento-v1-incluye-secciones-v2-sin")))
            }
        }

        if let perfiles = documento.perfilesInferencia {
            guard perfiles.count <= DocumentoBrida.maximoElementos, perfiles.allSatisfy(\.esValido) else {
                return .failure(.esquemaInvalido)
            }
            var vistos = Set<String>()
            for perfil in perfiles {
                guard vistos.insert(perfil.modeloId).inserted else {
                    return .failure(.duplicadosEnSeccion(TextosZona02e.t("core.importar-exportar-brida.perfiles-inferencia")))
                }
            }
        }
        if let recetas = documento.recetasModelos {
            guard recetas.count <= DocumentoBrida.maximoElementos, recetas.allSatisfy(\.esValida) else {
                return .failure(.esquemaInvalido)
            }
            var vistos = Set<String>()
            for receta in recetas {
                guard vistos.insert(receta.id).inserted else {
                    return .failure(.duplicadosEnSeccion(TextosZona02e.t("core.importar-exportar-brida.recetas-modelos")))
                }
            }
        }
        if let convs = documento.conversaciones {
            guard convs.count <= DocumentoBrida.maximoConversaciones else { return .failure(.esquemaInvalido) }
        }
        if let imagenes = documento.imagenesConversaciones {
            guard documento.version >= DocumentoBrida.versionConImagenes, documento.conversaciones != nil,
                  imagenes.count <= ImagenPegadaRespaldo.maximoCuantas, Set(imagenes.map(\.id)).count == imagenes.count,
                  imagenes.allSatisfy({ $0.datos.count <= ErrorChatVLM.maximoImagen }) else { return .failure(.esquemaInvalido) }
        }
        if let carpetas = documento.carpetasConversaciones {
            let ids = carpetas.map(\.id)
            let nombres = carpetas.map { $0.nombre.lowercased() }
            guard carpetas.count <= DocumentoBrida.maximoElementos,
                  Set(ids).count == ids.count,
                  Set(nombres).count == nombres.count,
                  carpetas.allSatisfy(\.esValida),
                  Set((documento.conversaciones ?? []).compactMap(\.carpetaID)).isSubset(of: ids) else { return .failure(.esquemaInvalido) }
        }
        if let colsX = documento.coleccionesX {
            guard colsX.count <= DocumentoBrida.maximoConversaciones, colsX.allSatisfy(esElementoXValido) else {
                return .failure(.esquemaInvalido)
            }
        }
        if let categorias = documento.categoriasX {
            guard documento.version >= DocumentoBrida.versionConCategoriasX, documento.coleccionesX != nil,
                  AlmacenCategoriasX.sonValidas(categorias) else { return .failure(.esquemaInvalido) }
        }
        if let cuentasBrutas = objeto["cuentas_referencia"] as? [[String: Any]] {
            let prohibidas = Set(["token", "secret", "password", "cookie", "api_key", "clave", "bearer"])
            for entrada in cuentasBrutas {
                if !Set(entrada.keys.map { $0.lowercased() }).isDisjoint(with: prohibidas) {
                    return .failure(.esquemaInvalido)
                }
            }
        }
        if case .failure(let error) = verificarIntegridad(documento) {
            return .failure(error)
        }
        if case .failure(let error) = verificarPaquete(documento) {
            return .failure(error)
        }
        return .success(documento)
    }

    /// Un manifiesto genera planes de `planificar` sin ejecutarlos: la
    /// confirmación sigue siendo obligatoria en la capa de descargas.
    public static func planesB2(desde manifiesto: [ModeloManifiesto]) -> [EntradaPlanCatalogo] {
        var vistas: Set<EntradaPlanCatalogo> = []
        return manifiesto.compactMap { modelo in
            switch modelo.origen {
            case "hf":
                return .hf(repo: modelo.id, revision: modelo.revision, archivo: modelo.archivo)
            case "civitai":
                return .civitai(modelo: modelo.id, version: modelo.revision, archivo: modelo.archivo)
            default:
                return nil
            }
        }.filter { vistas.insert($0).inserted }
    }

    private static func texto(_ valor: Any?, maximo: Int) -> String? {
        guard let texto = valor as? String else { return nil }
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty, !limpio.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
        return String(limpio.prefix(maximo))
    }
}
