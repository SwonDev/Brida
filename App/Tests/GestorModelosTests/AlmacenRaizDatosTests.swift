//
//  AlmacenRaizDatosTests.swift — raíz de las ranuras según BRIDA_BUILDS y BRIDA_DATA_ROOT
//
//  La política se comprueba con entorno explícito; los datos antiguos, con un detector
//  inyectado y carpetas temporales: ninguno consulta el /Volumes real ni abre volúmenes de red.
//

import Foundation
import Testing
@testable import GestorModelosCore

/// Detector falso: siempre reporta los mismos montajes (no consulta el sistema real).
private struct DetectorRaizFalso: DetectorVolumenes {
    let volumenes: [VolumenMontado]
    func montados() -> [VolumenMontado] { volumenes }
}

private func volumenLocal(_ ruta: String, uuid: String) -> VolumenMontado {
    VolumenMontado(uuid: uuid, nombre: URL(fileURLWithPath: ruta).lastPathComponent,
                   ruta: ruta, libreBytes: 0, totalBytes: 0, tipo: "apfs", externo: true)
}

private func carpetaTemporalRaiz(_ prefijo: String) throws -> URL {
    let carpeta = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
    return carpeta
}

/// Volumen local `Otro` con datos antiguos (`DATOS_ANTIGUOS/Brida`) y sin `AI/`.
private func volumenOtroConDatosAntiguos(_ raiz: URL) throws -> VolumenMontado {
    let volumen = raiz.appendingPathComponent("Otro", isDirectory: true)
    try FileManager.default.createDirectory(
        at: volumen.appendingPathComponent("DATOS_ANTIGUOS/Brida", isDirectory: true),
        withIntermediateDirectories: true)
    return volumenLocal(volumen.path, uuid: "uuid-Otro")
}

@Suite(.estadoDePruebaPropio)
struct AlmacenRaizDatosTests {
    private static let anteriores = NombresAnteriores(carpetaDatos: "DATOS_ANTIGUOS/Brida")

    @Test("Una instalación nueva no busca datos en ningún disco")
    func sinNombresAnterioresNoSeBusca() throws {
        let raiz = try carpetaTemporalRaiz("raiz-instalacion-nueva")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let detector = DetectorRaizFalso(volumenes: [try volumenOtroConDatosAntiguos(raiz)])
        #expect(AlmacenBrida.raizDatosBrida(
            detector: detector, configURL: raiz.appendingPathComponent("nada.json"),
            raizVolumenes: raiz.path, anteriores: NombresAnteriores()) == nil)
    }

    @Test("BRIDA_DATA_ROOT define la raíz de ranuras en su carpeta builds")
    func dataRootDefineRanuras() {
        let entorno = ["BRIDA_DATA_ROOT": "/datos/brida"]
        #expect(AlmacenBrida.esRutaDeRanuras("/datos/brida/builds/ranuras/1/almacen", entorno: entorno))
        #expect(!AlmacenBrida.esRutaDeRanuras("/datos/brida/tmp/ranuras/1/almacen", entorno: entorno))
    }

    @Test("BRIDA_BUILDS prevalece sobre BRIDA_DATA_ROOT")
    func buildsPrevaleceSobreDataRoot() {
        let entorno = ["BRIDA_BUILDS": "/otro/builds", "BRIDA_DATA_ROOT": "/datos/brida"]
        #expect(AlmacenBrida.esRutaDeRanuras("/otro/builds/ranuras/3/almacen", entorno: entorno))
        #expect(!AlmacenBrida.esRutaDeRanuras("/datos/brida/builds/ranuras/3/almacen", entorno: entorno))
    }

    @Test("Datos antiguos en un volumen local sin AI siguen encontrándose")
    func datosAntiguosEnVolumenLocal() throws {
        let raiz = try carpetaTemporalRaiz("raiz-datos-antiguos")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let volumen = raiz.appendingPathComponent("Datos", isDirectory: true)
        try FileManager.default.createDirectory(
            at: volumen.appendingPathComponent("DATOS_ANTIGUOS/Brida", isDirectory: true),
            withIntermediateDirectories: true)
        // Sin AI ni .brida-volumen la regla única no lo elige como biblioteca; los datos
        // antiguos de un volumen local se siguen encontrando (compatibilidad).
        let detector = DetectorRaizFalso(volumenes: [volumenLocal(volumen.path, uuid: "uuid-datos")])
        let resultado = AlmacenBrida.raizDatosBrida(
            detector: detector, configURL: raiz.appendingPathComponent("nada.json"),
            raizVolumenes: raiz.path, anteriores: Self.anteriores)
        #expect(resultado?.path == volumen.appendingPathComponent("DATOS_ANTIGUOS/Brida", isDirectory: true).path)
    }

    @Test("El troncal declarado sin la carpeta de datos antiguos no se devuelve y no se crean datos")
    func troncalSinDatosAntiguosNoSeDevuelve() throws {
        let raiz = try carpetaTemporalRaiz("raiz-troncal-sin-datos")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let volumen = raiz.appendingPathComponent("Datos", isDirectory: true)
        try FileManager.default.createDirectory(at: volumen.appendingPathComponent("AI", isDirectory: true),
                                                withIntermediateDirectories: true)
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "troncal": {"ruta": "\#(volumen.path)", "uuid": "uuid-datos", "nombre": "Datos"}}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorRaizFalso(volumenes: [volumenLocal(volumen.path, uuid: "uuid-datos")])
        let resultado = AlmacenBrida.raizDatosBrida(
            detector: detector, configURL: config, raizVolumenes: raiz.path, anteriores: Self.anteriores)
        #expect(resultado == nil, "la carpeta no existe: no se devuelve")
        #expect(!FileManager.default.fileExists(atPath: volumen.appendingPathComponent("DATOS_ANTIGUOS").path),
                "no se crean datos en un volumen sin avisar")
    }

    @Test("Varios volúmenes con datos antiguos: no se usa ninguno")
    func variosVolumenesConDatosAntiguos() throws {
        let raiz = try carpetaTemporalRaiz("raiz-varios-datos")
        defer { try? FileManager.default.removeItem(at: raiz) }
        var volumenes: [VolumenMontado] = []
        for nombre in ["Uno", "Dos"] {
            let volumen = raiz.appendingPathComponent(nombre, isDirectory: true)
            try FileManager.default.createDirectory(
                at: volumen.appendingPathComponent("DATOS_ANTIGUOS/Brida", isDirectory: true),
                withIntermediateDirectories: true)
            volumenes.append(volumenLocal(volumen.path, uuid: "uuid-\(nombre)"))
        }
        let detector = DetectorRaizFalso(volumenes: volumenes)
        let resultado = AlmacenBrida.raizDatosBrida(
            detector: detector, configURL: raiz.appendingPathComponent("nada.json"),
            raizVolumenes: raiz.path, anteriores: Self.anteriores)
        #expect(resultado == nil, "ambigüedad: se avisa y no se usa ninguno")
    }

    @Test("La raíz de ranuras usa los datos antiguos del troncal declarado")
    func ranurasDesdeTroncalDeclarado() throws {
        let raiz = try carpetaTemporalRaiz("raiz-troncal-ranuras")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let volumen = raiz.appendingPathComponent("Datos", isDirectory: true)
        for sub in ["AI", "DATOS_ANTIGUOS/Brida"] {
            try FileManager.default.createDirectory(at: volumen.appendingPathComponent(sub, isDirectory: true),
                                                    withIntermediateDirectories: true)
        }
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "troncal": {"ruta": "\#(volumen.path)", "uuid": "uuid-datos", "nombre": "Datos"}}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorRaizFalso(volumenes: [volumenLocal(volumen.path, uuid: "uuid-datos")])
        let prefijo = AlmacenBrida.prefijoDeRanuras(entorno: [:], detector: detector, configURL: config,
                                                    anteriores: Self.anteriores)
        #expect(prefijo == volumen.appendingPathComponent("DATOS_ANTIGUOS/Brida/builds/ranuras", isDirectory: true).path)
    }

    @Test("Troncal desconectado: no usa los datos antiguos de otro volumen local")
    func troncalDesconectadoNoUsaDatosDeOtroVolumen() throws {
        let raiz = try carpetaTemporalRaiz("raiz-troncal-desconectado")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let otro = try volumenOtroConDatosAntiguos(raiz)
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "troncal": {"ruta": "/Volumes/Desconectado", "uuid": "uuid-desconectado", "nombre": "Desconectado"}}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorRaizFalso(volumenes: [otro])
        let resultado = AlmacenBrida.raizDatosBrida(
            detector: detector, configURL: config, raizVolumenes: raiz.path, anteriores: Self.anteriores)
        #expect(resultado == nil, "con el troncal declarado desconectado no se elige otro volumen")
    }

    @Test("Troncal de formato no válido: no usa los datos antiguos de otro volumen local")
    func troncalFormatoInvalidoNoUsaDatosDeOtroVolumen() throws {
        let raiz = try carpetaTemporalRaiz("raiz-troncal-invalido")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let otro = try volumenOtroConDatosAntiguos(raiz)
        let config = raiz.appendingPathComponent("almacenamiento.json")
        // Una cadena en vez de objeto: `cargar` daría troncal nil; la comprobación cruda lo rechaza.
        try #"{"version": 1, "troncal": "Datos"}"#.write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorRaizFalso(volumenes: [otro])
        let resultado = AlmacenBrida.raizDatosBrida(
            detector: detector, configURL: config, raizVolumenes: raiz.path, anteriores: Self.anteriores)
        #expect(resultado == nil, "con el troncal de formato no válido no se elige otro volumen")
    }

    @Test("Troncal conectado sin carpeta de datos: no usa los datos antiguos de otro volumen local")
    func troncalConectadoSinCarpetaDeDatosNoUsaOtroVolumen() throws {
        let raiz = try carpetaTemporalRaiz("raiz-troncal-sin-datos-otro")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let troncal = raiz.appendingPathComponent("Datos", isDirectory: true)
        try FileManager.default.createDirectory(at: troncal.appendingPathComponent("AI", isDirectory: true),
                                                withIntermediateDirectories: true)
        let otro = try volumenOtroConDatosAntiguos(raiz)
        let config = raiz.appendingPathComponent("almacenamiento.json")
        try #"{"version": 1, "troncal": {"ruta": "\#(troncal.path)", "uuid": "uuid-Datos", "nombre": "Datos"}}"#
            .write(to: config, atomically: true, encoding: .utf8)
        let detector = DetectorRaizFalso(volumenes: [volumenLocal(troncal.path, uuid: "uuid-Datos"), otro])
        let resultado = AlmacenBrida.raizDatosBrida(
            detector: detector, configURL: config, raizVolumenes: raiz.path, anteriores: Self.anteriores)
        #expect(resultado == nil, "el troncal conectado sin datos no cae a otro volumen")
        #expect(!FileManager.default.fileExists(atPath: troncal.appendingPathComponent("DATOS_ANTIGUOS").path),
                "no se crean datos en el troncal")
    }
}
