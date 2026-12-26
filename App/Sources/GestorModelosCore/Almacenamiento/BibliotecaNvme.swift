//
//  BibliotecaNvme.swift — la regla única de la biblioteca `AI`
//
//  Resolución espejo de `rutas._detectar_nvme` (Python), la que manda para todos los
//  consumidores de la raíz de datos: raíz del estado del backend, base de las ranuras y
//  memoria del Asistente. Ninguno recorre `/Volumes` por su cuenta:
//    1. Troncal declarado: su biblioteca si la identidad coincide; si no, falla cerrada,
//       sin sustituto (ningún adicional ni candidato se usa como reemplazo).
//    2. Sin troncal: una única biblioteca declarada (adicionales) o un único montaje
//       montado con `AI/` o `.brida-volumen`; si hay más de una opción, falla cerrada.
//  La detección de candidatos lee solo la tabla de montajes (`getfsstat` sin tocar el
//  contenido) y no entra en volúmenes de red: solo se sondea contenido de un volumen
//  local. Los de red se enseñan por su nombre en Ajustes y se abren cuando el usuario
//  los elige.
//

import Foundation

public enum BibliotecaNvme {
    /// Placeholder de un volumen no montado: nadie lo crea, así que leer de él falla cerrado.
    /// Coincide con `NVME_NO_MONTADO` de Python.
    public static let noMontado = "__nvme_no_montado__"

    /// Biblioteca `AI` del único montaje. Devuelve `nil` cuando la resolución es ambigua
    /// o el volumen no coincide: los consumidores fallan cerrados, no buscan otra ruta.
    public static func detectar(
        configURL: URL,
        raizVolumenes: String = "/Volumes",
        detector: any DetectorVolumenes = DetectorVolumenesSistema()
    ) -> URL? {
        // Un troncal de formato no válido falla cerrada, sin caer a candidatos ni adicionales
        // (espejo de la comprobación de `_detectar_nvme` en Python). Se lee el JSON crudo porque
        // `ConfiguracionAlmacenamiento.cargar` vacía la configuración ante un fallo de decodificación.
        if troncalDeclaradoEsInvalido(en: configURL) { return nil }
        let montajes = detector.montados()
        let configuracion = ConfiguracionAlmacenamiento.cargar(de: configURL)

        // 1. El troncal es la decisión explícita del usuario. Si está configurado pero
        // desconectado o su identidad no coincide, no se elige ningún sustituto.
        if let troncal = configuracion.troncal {
            guard let volumen = montajes.first(where: { IdentificadorVolumen.mismo($0.uuid, troncal.uuid) }),
                  configuracion.puedeSerTroncal(volumen),
                  let biblioteca = biblioteca(volumen)
            else { return nil }
            return biblioteca
        }

        // 2. Sin troncal: una única biblioteca declarada, o un único montaje con AI/.brida-volumen.
        let declaradas = bibliotecasDeclaradas(config: configuracion, montajes: montajes)
        if declaradas.count == 1 { return declaradas[0] }
        if declaradas.count > 1 { return nil }

        let candidatos = montajes.filter { volumen in
            guard !volumen.esDeRed, esVolumenLocal(volumen.ruta) else { return false }
            guard volumen.ruta == raizVolumenes || volumen.ruta.hasPrefix(raizVolumenes + "/") else { return false }
            return bibliotecaValida(volumen: volumen)
        }
        guard let candidato = candidatos.first, candidatos.count == 1,
              let biblioteca = biblioteca(candidato)
        else { return nil }
        return biblioteca
    }

    /// `true` si `almacenamiento.json` declara un `troncal` que no es `null` ni un objeto
    /// decodificable como `AsignacionVolumen` (faltan `uuid`, `nombre` o `ruta`). Un `troncal`
    /// ausente o `null` no es inválido: entonces la detección continúa con las bibliotecas
    /// declaradas y los candidatos, como en Python.
    /// Internal: la comparten `detectar` y `AlmacenBrida.raizDatosBrida` (un solo criterio).
    static func troncalDeclaradoEsInvalido(en configURL: URL) -> Bool {
        let objeto: [String: Any]?
        do {
            objeto = try JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as? [String: Any]
        } catch {
            return false
        }
        guard let valor = objeto?["troncal"], !(valor is NSNull) else { return false }
        guard let diccionario = valor as? [String: Any] else { return true }
        do {
            let datosTroncal = try JSONSerialization.data(withJSONObject: diccionario)
            _ = try JSONDecoder().decode(AsignacionVolumen.self, from: datosTroncal)
            return false
        } catch {
            return true
        }
    }

    /// Biblioteca `AI` de un volumen: `<volumen>/AI` o `<casa>/Brida/AI` si es el volumen de sistema
    /// (espejo de `raiz_modelos`). `nil` si la ruta colgaría de la raíz del sistema.
    private static func biblioteca(_ volumen: VolumenMontado) -> URL? {
        RaizModelos.modelos(raizVolumen: volumen.ruta,
                            carpetaPersonal: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Bibliotecas declaradas en `almacenamiento.json` (troncal y adicionales) cuyo volumen
    /// está montado y su identidad coincide: espejo de `_bibliotecas_declaradas`. Un adicional sin `tipos` no es un
    /// destino: su disco solo conserva una biblioteca anterior o los motores.
    static func bibliotecasDeclaradas(config: ConfiguracionAlmacenamiento,
                                     montajes: [VolumenMontado]) -> [URL] {
        var bibliotecas: [URL] = []
        let asignaciones: [AsignacionVolumen] = [config.troncal].compactMap { $0 }
            + config.adicionales.filter { !$0.tipos.isEmpty }.map(\.volumen)
        for asignacion in asignaciones {
            guard let volumen = montajes.first(where: { IdentificadorVolumen.mismo($0.uuid, asignacion.uuid) }),
                  config.puedeSerTroncal(volumen),
                  let ruta = biblioteca(volumen)
            else { continue }
            bibliotecas.append(ruta)
        }
        return bibliotecas
    }

    /// Biblioteca `AI` del volumen si existe, o el marcador `.brida-volumen` existe.
    /// Sin abrir el contenido: un stat sobre un montaje local no es un uso de red.
    static func bibliotecaValida(volumen: VolumenMontado) -> Bool {
        let biblioteca = URL(fileURLWithPath: volumen.ruta).appendingPathComponent("AI")
        if FileManager.default.fileExists(atPath: biblioteca.path) { return true }
        return FileManager.default.fileExists(atPath: volumen.ruta + "/.brida-volumen")
    }
}