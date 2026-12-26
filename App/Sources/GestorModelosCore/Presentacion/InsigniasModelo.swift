//
//  InsigniasModelo.swift — insignias de formato, cuantización y mezcla de expertos
//
//  Reglas puras, sin UI: leen el identificador o el nombre visible del modelo y
//  devuelven lo que el nombre declara. No deducen la modalidad (esa la publica el
//  backend) ni el motor (lo declara el inventario): solo lo que el nombre dice.
//  Cada insignia trae su texto visible y su frase accesible para VoiceOver.
//

import Foundation

/// Formato de pesos reconocible por el nombre del repositorio o del archivo.
public enum FormatoPesos: String, Sendable, CaseIterable {
    case mlx = "MLX"
    case gguf = "GGUF"
    case coreML = "Core ML"
    case onnx = "ONNX"
    case safetensors = "safetensors"
    case pytorch = "PyTorch"

    /// Frase accesible: «Formato MLX», «Formato Core ML»…
    public var accesible: String { TextosZona02e.t("core.insignias-modelo.formato", rawValue) }
}

/// Mezcla de expertos (MoE): parámetros totales y activos por token, en miles de millones.
public struct MezclaExpertos: Sendable, Equatable {
    public let totalB: Double
    public let activosB: Double

    /// «30B·A3B»: el formato visible que pide la ficha de Recomendados.
    public var texto: String { "\(Self.numero(totalB))B·A\(Self.numero(activosB))B" }

    /// Frase accesible con las cifras completas, sin abreviaturas.
    public var accesible: String {
        TextosZona02e.t("core.insignias-modelo.mezcla-expertos-mil-millones-parametros-mil", Self.numero(totalB), Self.numero(activosB))
    }

    static func numero(_ valor: Double) -> String {
        valor.rounded() == valor ? String(Int(valor)) : String(valor)
    }
}

/// Una insignia lista para pintar: texto corto y frase para lectores de pantalla.
public struct InsigniaModeloTexto: Sendable, Equatable, Identifiable {
    public enum Tipo: String, Sendable { case formato, cuantizacion, moe }

    public let tipo: Tipo
    public let texto: String
    public let accesible: String

    public var id: String { "\(tipo.rawValue):\(texto)" }
}

/// Lo que un nombre de modelo declara sobre su formato, cuantización y MoE.
public struct InsigniasModelo: Sendable, Equatable {
    public let formato: FormatoPesos?
    public let cuantizacion: String?
    public let cuantizacionAccesible: String?
    public let moe: MezclaExpertos?

    /// Insignias en orden de lectura: formato, cuantización y MoE. Las ausentes no aparecen.
    public var insignias: [InsigniaModeloTexto] {
        var resultado: [InsigniaModeloTexto] = []
        if let formato {
            resultado.append(.init(tipo: .formato, texto: formato.rawValue, accesible: formato.accesible))
        }
        if let cuantizacion {
            resultado.append(.init(tipo: .cuantizacion, texto: cuantizacion,
                                   accesible: cuantizacionAccesible ?? TextosZona02e.t("core.insignias-modelo.cuantizacion", cuantizacion)))
        }
        if let moe {
            resultado.append(.init(tipo: .moe, texto: moe.texto, accesible: moe.accesible))
        }
        return resultado
    }

    /// Lee el identificador (`mlx-community/Qwen3-4B-4bit`) y el nombre visible (`ace_step_1.5_turbo_aio.safetensors`).
    public static func desde(id: String?, nombre: String?) -> InsigniasModelo {
        let fichas = fichas([id, nombre].compactMap { $0 }.joined(separator: " "))
        let formato = formatoDe(fichas)
        let (cuant, accesible) = cuantizacionDe(fichas)
        return InsigniasModelo(formato: formato, cuantizacion: cuant, cuantizacionAccesible: accesible,
                               moe: moeDe(fichas))
    }

    /// Como `desde(id:nombre:)`, pero la cuantización también se lee de los archivos del repositorio.
    /// Una sola cuantización se muestra tal cual («Q4_K_M»); varias, con esa palabra en el idioma de la app.
    public static func desde(id: String?, nombre: String?, cuantizaciones: [String]) -> InsigniasModelo {
        let base = desde(id: id, nombre: nombre)
        guard base.cuantizacion == nil, let unica = cuantizaciones.first else { return base }
        if cuantizaciones.count > 1 {
            return InsigniasModelo(formato: base.formato, cuantizacion: TextosZona02e.t("core.insignias-modelo.varias"),
                                   cuantizacionAccesible: TextosZona02e.t("core.insignias-modelo.varias-cuantizaciones-repositorio"),
                                   moe: base.moe)
        }
        let lectura = desde(id: unica, nombre: nil)
        return InsigniasModelo(formato: base.formato, cuantizacion: lectura.cuantizacion,
                               cuantizacionAccesible: lectura.cuantizacionAccesible, moe: base.moe)
    }

    /// Sin la insignia que el nombre visible ya dice («Qwen4 35B-A3B» no necesita «35B·A3B» al lado).
    public func sinRepetir(_ visible: String) -> InsigniasModelo {
        func fichas(_ texto: String) -> String { Self.fichas(texto).joined(separator: " ") }
        let nombre = " \(fichas(visible)) "
        return InsigniasModelo(
            formato: formato, cuantizacion: cuantizacion, cuantizacionAccesible: cuantizacionAccesible,
            moe: moe.flatMap { nombre.contains(" \(fichas($0.texto)) ") ? nil : $0 })
    }

    // MARK: Lectura del nombre

    /// Fichas en minúsculas separadas por cualquier carácter que no sea letra o dígito.
    /// Un punto solo se conserva entre dos dígitos (`1.5`, `3.0`); en otro caso separa,
    /// para que `m.gguf` o `fastvit.mlpackage` den `gguf` y `mlpackage` por separado.
    static func fichas(_ texto: String) -> [String] {
        let caracteres = Array(texto.lowercased())
        var resultado: [String] = []
        var actual = ""
        for (indice, caracter) in caracteres.enumerated() {
            let entreDigitos = caracter == "."
                && indice > 0 && caracteres[indice - 1].isNumber
                && indice + 1 < caracteres.count && caracteres[indice + 1].isNumber
            if caracter.isLetter || caracter.isNumber || entreDigitos {
                actual.append(caracter)
            } else if !actual.isEmpty {
                resultado.append(actual)
                actual = ""
            }
        }
        if !actual.isEmpty { resultado.append(actual) }
        return resultado
    }

    static func formatoDe(_ fichas: [String]) -> FormatoPesos? {
        let conjunto = Set(fichas)
        let orden: [(FormatoPesos, Bool)] = [
            (.mlx, conjunto.contains("mlx")),
            (.gguf, conjunto.contains("gguf")),
            (.coreML, conjunto.contains("coreml") || conjunto.contains("mlpackage")),
            (.onnx, conjunto.contains("onnx")),
            (.safetensors, conjunto.contains("safetensors")),
            (.pytorch, conjunto.contains("pytorch") || conjunto.contains("pth")),
        ]
        return orden.first { $0.1 }?.0
    }

    /// Cuantización declarada: `4bit`, `8-bit`, `int8`, `q4_k_m`, `fp8`, `bf16`, `mxfp4`…
    static func cuantizacionDe(_ fichas: [String]) -> (String?, String?) {
        // Q4_K_M, Q5_0, Q8_0 (GGUF): el `_` separa fichas, así que se vuelven a unir.
        for (indice, ficha) in fichas.enumerated() where esQGguf(ficha) {
            var partes = [ficha]
            var siguiente = indice + 1
            while siguiente < fichas.count, partes.count < 3, fichas[siguiente].count <= 1 || fichas[siguiente] == "k" {
                partes.append(fichas[siguiente])
                siguiente += 1
            }
            let texto = partes.joined(separator: "_").uppercased()
            return (texto, TextosZona02e.t("core.insignias-modelo.cuantizacion", texto))
        }
        for (indice, ficha) in fichas.enumerated() {
            // 4bit y 8bits, o «4 bit» y «4 bits» partidos por el guion o el espacio.
            if ficha == "bit" || ficha == "bits" {
                guard indice > 0, Int(fichas[indice - 1]) != nil else { continue }
                let digitos = fichas[indice - 1]
                return ("\(digitos) bits", TextosZona02e.t("core.insignias-modelo.cuantizacion-bits", digitos))
            } else if ficha.hasSuffix("bit") || ficha.hasSuffix("bits") {
                let digitos = ficha.prefix { $0.isNumber }
                if Int(digitos) != nil { return ("\(digitos) bits", TextosZona02e.t("core.insignias-modelo.cuantizacion-bits", digitos)) }
            }
        }
        let tipos: [String: String] = [
            "fp4": "FP4", "fp8": "FP8", "fp16": "FP16", "fp32": "FP32", "bf16": "BF16",
            "int4": "INT4", "int8": "INT8", "mxfp4": "MXFP4", "nvfp4": "NVFP4",
        ]
        for ficha in fichas {
            if let texto = tipos[ficha] { return (texto, TextosZona02e.t("core.insignias-modelo.cuantizacion", texto)) }
        }
        return (nil, nil)
    }

    /// `q4`, `q8`… seguido de dígitos o de las letras de GGUF: `q4_k_m`, `q5_0`.
    static func esQGguf(_ ficha: String) -> Bool {
        guard ficha.count == 2, ficha.hasPrefix("q"), let digito = ficha.last else { return false }
        return digito.isNumber
    }

    /// `30b-a3b`, `Edge0-8B-A1B`: total y activos. Sin el par, no hay MoE declarado.
    static func moeDe(_ fichas: [String]) -> MezclaExpertos? {
        for ficha in fichas {
            // Una ficha `a3b` pegada a otra `30b` (el guion ya las separó).
            guard ficha.hasPrefix("a"), let activos = cifraConB(ficha.dropFirst()) else { continue }
            guard let indice = fichas.firstIndex(of: ficha), indice > 0,
                  let total = cifraConB(fichas[indice - 1][...]) else { continue }
            guard total > activos, activos > 0 else { continue }
            return MezclaExpertos(totalB: total, activosB: activos)
        }
        return nil
    }

    /// `3b` → 3; `1.5b` → 1.5; cualquier otra ficha → nil.
    static func cifraConB(_ ficha: Substring) -> Double? {
        guard ficha.hasSuffix("b") else { return nil }
        let numero = ficha.dropLast()
        guard !numero.isEmpty, numero.allSatisfy({ $0.isNumber || $0 == "." }),
              let valor = Double(numero), valor.isFinite, valor > 0 else { return nil }
        return valor
    }
}
