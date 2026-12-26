//
//  BibliotecasConservadas.swift — lo que un cambio de almacén deja donde estaba
//
//  Espejo de `almacenamiento_config._declarar_lo_que_se_queda` (Python). La biblioteca anterior y el disco de los
//  motores se declaran en `adicionales`: sin declarar, el backend no los lee ni los usa.
//

import Foundation

/// Dónde está una carpeta, sin tocarla: por la tabla de montajes y por su texto.
enum UbicacionCarpeta: Equatable {
    case esteMac
    case volumen(VolumenMontado)
    /// Cuelga de `/Volumes` y su disco no está.
    case discoAusente

    static func de(_ ruta: String, montados: [VolumenMontado]) -> UbicacionCarpeta {
        let externos = montados.filter { $0.ruta != "/" && ruta.estaDentro(de: $0.ruta) }
        if let volumen = externos.max(by: { $0.ruta.count < $1.ruta.count }) { return .volumen(volumen) }
        return ruta.estaDentro(de: "/Volumes") ? .discoAusente : .esteMac
    }
}

extension String {
    /// La propia carpeta o algo dentro de ella. macOS no distingue mayúsculas en estas rutas.
    func estaDentro(de carpeta: String) -> Bool {
        let base = Self.comparable(carpeta), ruta = Self.comparable(self)
        return ruta == base || ruta.hasPrefix(base == "/" ? base : base + "/")
    }

    private static func comparable(_ ruta: String) -> String {
        var normalizada = URL(fileURLWithPath: ruta).standardizedFileURL.path.lowercased()
        // En macOS `standardizedFileURL` quita `/private` de forma desigual (`/private/tmp/x` → `/tmp/x`,
        // `/private/tmp/x/AI` → `/private/tmp/x/AI`). Normalizamos estos tres enlaces para comparar por texto.
        for prefijo in ["/private/tmp", "/private/var", "/private/etc"] {
            if normalizada == prefijo || normalizada.hasPrefix(prefijo + "/") {
                normalizada.removeFirst("/private".count)
                break
            }
        }
        return normalizada
    }
}

extension ConfiguracionAlmacenamiento {
    /// El disco declarado que contiene `ruta`. El del Mac («/») solo cubre lo suyo, nunca otro disco.
    func declaracion(de ruta: String, montados: [VolumenMontado]) -> AsignacionVolumen? {
        let enEsteMac = UbicacionCarpeta.de(ruta, montados: montados) == .esteMac
        return ([troncal].compactMap { $0 } + adicionales.map(\.volumen))
            .filter { $0.ruta == "/" ? enEsteMac : ruta.estaDentro(de: $0.ruta) }
            .max { $0.ruta.count < $1.ruta.count }
    }

    /// La biblioteca que se usaba con esta configuración: la de `raices.json` y, sin ella, la del troncal.
    func bibliotecaEnUso(raices: [String: String], carpetaPersonal: URL) -> URL? {
        if let nvme = raices["nvme"], nvme.hasPrefix("/") {
            return URL(fileURLWithPath: nvme, isDirectory: true).standardizedFileURL
        }
        return troncal.flatMap { RaizModelos.modelos(raizVolumen: $0.ruta, carpetaPersonal: carpetaPersonal) }
    }

    /// Declara la biblioteca que se usaba con `antes`, si tiene modelos, no es la nueva y no se ha copiado a ella.
    mutating func conservarBiblioteca(_ biblioteca: URL, hfHub: String?, nueva: URL, copiada: Bool,
                                      antes: ConfiguracionAlmacenamiento, montados: [VolumenMontado]) {
        let raiz = biblioteca.path
        for indice in adicionales.indices {
            adicionales[indice].bibliotecas.removeAll { Self.mismaCarpeta($0.raiz, nueva.path) || Self.mismaCarpeta($0.raiz, raiz) }
        }
        guard !copiada, !Self.mismaCarpeta(raiz, nueva.path) else { return }
        let habitual = biblioteca.appendingPathComponent("huggingface/hub").path
        let propia = hfHub.flatMap { $0.estaDentro(de: raiz) && !Self.mismaCarpeta($0, habitual) ? $0 : nil }
        guard Self.tieneModelos(biblioteca, hfHub: propia, montados: montados) else { return }
        anotar(raiz, biblioteca: BibliotecaAnterior(raiz: raiz, hfHub: propia), antes: antes, montados: montados)
    }

    /// Deja declarados los discos que alojan una carpeta de `raices.json`, y retira los que ya no guardan nada.
    public mutating func cubrir(raices: [String: String], antes: ConfiguracionAlmacenamiento, montados: [VolumenMontado]) {
        adicionales.removeAll { $0.tipos.isEmpty && $0.bibliotecas.isEmpty }
        for ruta in raices.sorted(by: { $0.key < $1.key }).map(\.value) where ruta.hasPrefix("/") {
            guard UbicacionCarpeta.de(ruta, montados: montados) != .esteMac,
                  declaracion(de: ruta, montados: montados) == nil else { continue }
            anotar(ruta, antes: antes, montados: montados)
        }
    }

    private mutating func anotar(_ ruta: String, biblioteca: BibliotecaAnterior? = nil,
                                 antes: ConfiguracionAlmacenamiento, montados: [VolumenMontado]) {
        guard let disco = antes.declaracion(de: ruta, montados: montados) ?? Self.disco(de: ruta, montados: montados)
        else { return }
        let conservadas = [biblioteca].compactMap { $0 }
        if let indice = adicionales.firstIndex(where: { $0.volumen.ruta == disco.ruta }) {
            adicionales[indice].bibliotecas += conservadas
        } else {
            adicionales.append(VolumenAdicional(volumen: disco, tipos: [], bibliotecas: conservadas))
        }
    }

    /// Un disco de red sin declarar se queda sin declarar: su identidad la confirma la persona en Ajustes.
    private static func disco(de ruta: String, montados: [VolumenMontado]) -> AsignacionVolumen? {
        let volumen: VolumenMontado? = switch UbicacionCarpeta.de(ruta, montados: montados) {
        case .volumen(let volumen): volumen.esDeRed ? nil : volumen
        case .esteMac: montados.first { $0.ruta == "/" }
        case .discoAusente: nil
        }
        return volumen.map { AsignacionVolumen(uuid: $0.uuid, nombre: $0.nombre, ruta: $0.ruta) }
    }

    /// La de un disco que ahora no está cuenta como llena: volverá con lo que tenía.
    private static func tieneModelos(_ biblioteca: URL, hfHub: String?, montados: [VolumenMontado]) -> Bool {
        if UbicacionCarpeta.de(biblioteca.path, montados: montados) == .discoAusente { return true }
        let carpetas = ["huggingface/hub", "models", "imagen", "packs"].map { biblioteca.appendingPathComponent($0) }
            + [hfHub].compactMap { $0.map { URL(fileURLWithPath: $0) } }
        return carpetas.contains {
            let dentro = try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles)
            return dentro?.isEmpty == false
        }
    }

    private static func mismaCarpeta(_ una: String, _ otra: String) -> Bool {
        una.estaDentro(de: otra) && otra.estaDentro(de: una)
    }
}
