//
//  LectorGLB.swift — lectura y validación de GLB
//
//  Contenedor glTF-Binario: cabecera de 12 bytes (magic «glTF», versión 2 y
//  longitud total) seguida de chunks alineados a 4; el primero es JSON y los
//  demás llevan datos BIN. Valida la estructura completa —las mismas reglas
//  que exigía el visor de la Galería, ahora en un único mecanismo— y resume
//  la escena para la ficha del resultado 3D: mallas, primitivas, materiales,
//  texturas e imágenes. No decodifica la geometría; eso lo hace el visor
//  (SceneKit/GLTFKit2).
//

import Foundation

public enum LectorGLError: Error, Equatable, Sendable {
    case ilegible            // no se pudo leer el archivo
    case corto               // menos de 20 bytes: ni cabecera ni chunk
    case demasiadoGrande     // por encima del límite de lectura
    case magia               // no empieza con «glTF»
    case version(Int)        // versión glTF distinta de 2
    case longitud            // la longitud declarada no es la del archivo
    case chunkJSON           // el primer chunk no es JSON, vacío o fuera de rango
    case chunkRango          // un chunk posterior se sale del archivo
    case jsonInvalido        // el JSON no trae asset, scenes, nodes ni meshes
    case referenciaExterna   // buffers o imágenes con uri externo al archivo
}

extension LectorGLError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .ilegible: TextosZona02e.t("core.lector-glb.no-pudo-leer-archivo-glb")
        case .corto: TextosZona02e.t("core.lector-glb.archivo-glb-esta-incompleto-le-faltan")
        case .demasiadoGrande: TextosZona02e.t("core.lector-glb.glb-supera-limite", FormatoNumeros.bytes(LectorGLB.limiteBytes))
        case .magia: TextosZona02e.t("core.lector-glb.archivo-no-es-glb-no-empieza")
        case .version(let v): TextosZona02e.t("core.lector-glb.glb-declara-version-gltf-solo-admite", v)
        case .longitud: TextosZona02e.t("core.lector-glb.longitud-declarada-glb-no-coincide-con")
        case .chunkJSON: TextosZona02e.t("core.lector-glb.glb-le-falta-cabecera-datos-valida")
        case .chunkRango: TextosZona02e.t("core.lector-glb.chunks-glb-estan-corruptos-o-salen")
        case .jsonInvalido: TextosZona02e.t("core.lector-glb.glb-no-contiene-escena-gltf-valida")
        case .referenciaExterna: TextosZona02e.t("core.lector-glb.glb-intenta-cargar-recursos-externos-archivo")
        }
    }
}

public struct ResumenGLB: Equatable, Sendable {
    public let bytes: Int
    public let version: Int
    public let meshes: Int
    public let primitivas: Int
    public let materiales: Int
    public let texturas: Int
    public let imagenes: Int

    public init(bytes: Int, version: Int, meshes: Int, primitivas: Int,
                materiales: Int, texturas: Int, imagenes: Int) {
        self.bytes = bytes; self.version = version; self.meshes = meshes
        self.primitivas = primitivas; self.materiales = materiales
        self.texturas = texturas; self.imagenes = imagenes
    }

    /// Texturizada cuando declara texturas con su imagen (PBR horneado, como TRELLIS.2).
    public var texturizada: Bool { texturas > 0 && imagenes > 0 }

    /// Resumen legible para la ficha del resultado; cifras con su unidad.
    public var descripcion: String {
        let mallas = "\(FormatoNumeros.entero(meshes)) \(FormatoNumeros.plural(meshes, TextosZona02e.t("core.lector-glb.malla"), TextosZona02e.t("core.lector-glb.mallas")))"
        let caras = "\(FormatoNumeros.entero(primitivas)) \(FormatoNumeros.plural(primitivas, TextosZona02e.t("core.lector-glb.primitiva"), TextosZona02e.t("core.lector-glb.primitivas")))"
        let base = "\(mallas) · \(caras)"
        return texturizada
            ? "\(base) · \(FormatoNumeros.entero(texturas)) \(FormatoNumeros.plural(texturas, TextosZona02e.t("core.lector-glb.textura"), TextosZona02e.t("core.lector-glb.texturas"))) PBR"
            : base
    }
}

public nonisolated enum LectorGLB {
    /// Un GLB de TRELLIS.2 a 512 pesa ~8 MB y a 1024 decenas de MB; 512 MiB da
    /// margen sin abrir archivos desmedidos.
    public static let limiteBytes: Int64 = 512 * 1024 * 1024
    private static let limiteJSON = 16 * 1024 * 1024

    /// `limite` admite un valor menor solo para pruebas; el valor por defecto es la cota de producción.
    public static func leer(_ url: URL, limite: Int64 = limiteBytes) throws -> ResumenGLB {
        // Comprueba el tamaño en disco antes de leer: un GLB desmedido no llega nunca a mapearse.
        if let tamano = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           Int64(tamano) > limite {
            throw LectorGLError.demasiadoGrande
        }
        let datos: Data
        do { datos = try Data(contentsOf: url, options: .mappedIfSafe) }
        catch { throw LectorGLError.ilegible }
        let bytes = datos.count
        guard bytes >= 20 else { throw LectorGLError.corto }
        guard Int64(bytes) <= limite else { throw LectorGLError.demasiadoGrande }
        guard enteroLE(datos, 0) == 0x4654_6C67 else { throw LectorGLError.magia }
        let version = Int(enteroLE(datos, 4))
        guard version == 2 else { throw LectorGLError.version(version) }
        guard enteroLE(datos, 8) == UInt32(truncatingIfNeeded: bytes) else { throw LectorGLError.longitud }
        let bytesJSON = Int(enteroLE(datos, 12))
        guard enteroLE(datos, 16) == 0x4E4F_534A, bytesJSON > 0, bytesJSON <= limiteJSON,
              bytesJSON <= bytes - 20 else { throw LectorGLError.chunkJSON }
        let json = datos.subdata(in: 20..<(20 + bytesJSON))
        guard let texto = String(data: json, encoding: .utf8),
              let objeto = try? JSONSerialization.jsonObject(with: Data(texto.utf8)),
              let raiz = objeto as? [String: Any],
              raiz["asset"] is [String: Any],
              raiz["scenes"] is [[String: Any]],
              raiz["nodes"] is [[String: Any]],
              raiz["meshes"] is [[String: Any]] else { throw LectorGLError.jsonInvalido }
        for campo in ["buffers", "images"] {
            guard let recursos = raiz[campo] as? [[String: Any]] else { continue }
            for recurso in recursos {
                if let uri = recurso["uri"] as? String, !uri.hasPrefix("data:") {
                    throw LectorGLError.referenciaExterna
                }
            }
        }
        var desplazamiento = 20 + bytesJSON
        while desplazamiento < bytes {
            guard desplazamiento <= bytes - 8 else { throw LectorGLError.chunkRango }
            let bytesBloque = Int(enteroLE(datos, desplazamiento))
            guard bytesBloque >= 0, bytesBloque <= bytes - desplazamiento - 8 else { throw LectorGLError.chunkRango }
            desplazamiento += 8 + bytesBloque
        }
        guard desplazamiento == bytes else { throw LectorGLError.chunkRango }
        let meshes = raiz["meshes"] as? [[String: Any]] ?? []
        let primitivas = meshes.reduce(0) { $0 + (($1["primitives"] as? [Any])?.count ?? 0) }
        return ResumenGLB(bytes: bytes, version: version, meshes: meshes.count, primitivas: primitivas,
                          materiales: (raiz["materials"] as? [Any])?.count ?? 0,
                          texturas: (raiz["textures"] as? [Any])?.count ?? 0,
                          imagenes: (raiz["images"] as? [Any])?.count ?? 0)
    }

    private static func enteroLE(_ datos: Data, _ offset: Int) -> UInt32 {
        UInt32(datos[offset]) | UInt32(datos[offset + 1]) << 8
            | UInt32(datos[offset + 2]) << 16 | UInt32(datos[offset + 3]) << 24
    }
}