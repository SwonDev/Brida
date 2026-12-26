// RaizCacheInstantaneas.swift — resolución segura.

import Darwin
import Foundation
import GestorModelosCore

/// Resuelve la raíz de caché desde las raíces configurables del gestor de modelos.
/// Si el backend no declara `estado`, la caché queda bajo el volumen AI
/// configurado. Si el troncal no está montado, devuelve `nil` y la app sigue sin
/// caché persistente; nunca crea una ruta sustituta bajo el hogar.
nonisolated enum RaizCacheInstantaneas {
    static func porOmision(
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        gestor: FileManager = .default,
        detectarNVMe: ((FileManager) -> URL?)? = nil,
        volumenTroncalMontado: (() -> Bool)? = nil
    ) -> URL? {
        // La raíz de modelos sale de la regla única (la misma que deriva el backend), nunca de «raíz + AI».
        let nvmeDetectado = detectarNVMe.map { $0(gestor) } ?? AlmacenamientoConfig.raizModelos
        let nvmeMontado = volumenTroncalMontado?() ?? (nvmeDetectado != nil)
        let configDir: URL
        if let ruta = entorno["BRIDA_CONFIG_DIR"], !ruta.isEmpty {
            guard let valida = validarRaiz(ruta, home: home, gestor: gestor) else { return nil }
            configDir = valida
        } else {
            configDir = home.appendingPathComponent(".config/brida", isDirectory: true)
        }
        let archivo = configDir.appendingPathComponent("raices.json")
        if gestor.fileExists(atPath: archivo.path) {
            guard let datos = try? Data(contentsOf: archivo),
                  let objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any]
            else { return nil }
            guard Set(objeto.keys).isSubset(of: ["nvme", "hf_hub", "runtimes", "generaciones", "estado"]) else {
                return nil
            }
            if let estado = objeto["estado"] {
                guard let ruta = estado as? String,
                      let raiz = validarRaiz(ruta, home: home, gestor: gestor)
                else { return nil }
                guard !esRutaDelTroncal(raiz) || nvmeMontado else { return nil }
                return raiz
            }
            if let valorNVMe = objeto["nvme"] {
                guard let nvme = valorNVMe as? String,
                      let raizNVMe = validarRaiz(nvme, home: home, gestor: gestor) else { return nil }
                guard !esRutaDelTroncal(raizNVMe) || nvmeMontado else { return nil }
                return raizNVMe.appendingPathComponent("estado/gestor-modelos", isDirectory: true)
            }
        }

        if let nvme = nvmeDetectado,
           let raiz = validarRaiz(nvme.path, home: home, gestor: gestor) {
            return raiz.appendingPathComponent("estado/gestor-modelos", isDirectory: true)
        }
        return nil
    }

    /// La ruta vive en la carpeta escribible del troncal (la del contrato; con el troncal en el volumen de
    /// sistema es `<casa>/Brida`, no la raíz del sistema).
    private static func esRutaDelTroncal(_ url: URL) -> Bool {
        guard let raiz = AlmacenamientoConfig.raizEscribibleTroncal?.standardizedFileURL.path else { return false }
        let ruta = url.standardizedFileURL.path
        return ruta == raiz || ruta.hasPrefix(raiz + "/")
    }

    static func validarRaiz(_ texto: String, home: URL, gestor: FileManager) -> URL? {
        let recortada = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandida: String
        if recortada == "~" {
            expandida = home.path
        } else if recortada.hasPrefix("~/") {
            expandida = home.appendingPathComponent(String(recortada.dropFirst(2))).path
        } else {
            expandida = recortada
        }
        guard expandida.hasPrefix("/"), !expandida.isEmpty,
              !expandida.split(separator: "/").contains("..") else { return nil }
        guard let url = Self.resolverRutaExistente(
            URL(fileURLWithPath: expandida, isDirectory: true), gestor: gestor),
              let biblioteca = Self.resolverRutaExistente(
                home.appendingPathComponent("Library", isDirectory: true), gestor: gestor)
        else { return nil }
        let ruta = url.path
        let rutaBiblioteca = biblioteca.path
        guard ruta != "/", ruta != rutaBiblioteca,
              !ruta.hasPrefix(rutaBiblioteca + "/") else { return nil }
        var esDirectorio = ObjCBool(false)
        if gestor.fileExists(atPath: ruta, isDirectory: &esDirectorio), !esDirectorio.boolValue { return nil }
        var ancestro = url
        while !gestor.fileExists(atPath: ancestro.path) {
            let padre = ancestro.deletingLastPathComponent()
            guard padre.path != ancestro.path else { return nil }
            ancestro = padre
        }
        guard gestor.isWritableFile(atPath: ancestro.path) else { return nil }
        return url
    }

    /// Resuelve los enlaces simbólicos incluso cuando los últimos componentes todavía no existen.
    private static func resolverRutaExistente(_ url: URL, gestor: FileManager) -> URL? {
        var existente = url.standardizedFileURL
        var pendientes: [String] = []
        while !gestor.fileExists(atPath: existente.path) {
            guard existente.path != "/", !existente.lastPathComponent.isEmpty else { return nil }
            pendientes.append(existente.lastPathComponent)
            let padre = existente.deletingLastPathComponent()
            guard padre.path != existente.path else { return nil }
            existente = padre
        }
        var resuelta = existente.resolvingSymlinksInPath().standardizedFileURL
        for componente in pendientes.reversed() {
            resuelta.appendPathComponent(componente, isDirectory: true)
        }
        return resuelta.standardizedFileURL
    }

}
