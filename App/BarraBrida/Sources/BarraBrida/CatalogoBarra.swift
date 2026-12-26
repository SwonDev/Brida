//
//  CatalogoBarra.swift — el catálogo de chat, tal como lo lee el menú actual
//
//  Se resuelven `compartido` (puerto y servicio), los motores disponibles y los
//  niveles reales de razonamiento. Los nombres visibles salen de
//  `NombreModelo.visible`, la misma función que usa la app.
//

import Foundation
import GestorModelosCore

public enum ValorPlantillaBarra: Sendable, Equatable {
    case texto(String)
    case booleano(Bool)
    case numero(Double)

    public var clave: String {
        switch self {
        case let .texto(valor): return valor
        case let .booleano(valor): return valor ? "true" : "false"
        case let .numero(valor): return "\(valor)"
        }
    }
}

public struct SpecBarra: Sendable, Equatable {
    public let id: String
    public let motor: String?
    public let motorElegido: String?
    public let puerto: Int?
    public let servicio: String?
    public let contexto: Int?
    public let contextoMax: Int?
    public let vision: Bool
    public let pesosGib: Double?
    public let kvKibPorToken: Double?
    public let razonamientoDefecto: String?
    public let razonamientoForzar: Bool
    public let plantillaRazonamiento: [String: ValorPlantillaBarra]
    public let motores: [String]
    public let medir: Bool
    public let tokSMedido: Double?
    /// Nombre completo que declara el catálogo (proveedor/modelo y cuantización), si lo hay.
    public var nombreCatalogo: String? = nil
    /// `--no-mmap`: el motor copia los pesos a su memoria y la huella ya los cuenta.
    public var sinMapear = false
    public var puertoFijo = false
    /// El límite de memoria que se pone su motor (`memoria.tope_propio_gib`); nil si no tiene.
    public var topePropioGib: Double? = nil
    /// Si los pesos quedan fuera de la huella del proceso (llama.cpp mapea el GGUF).
    public var mapeaPesos: Bool { (motorActual ?? "").hasPrefix("llamacpp") && !sinMapear }
    /// Catálogo que declara un servidor compartido propio (servicio + puerto).
    public var propio: Bool { servicio != nil && puerto != nil }
    public var motorActual: String? { motorElegido ?? motor }
    /// Nombre del catálogo o, si no lo declara, el identificador: lo que se enseña en la ayuda.
    public var nombreCompleto: String { nombreCatalogo ?? id }
    public var nombreVisible: String { NombreModelo.visible(nombreCompleto).nombre }
    public var insigniasPrecision: [String] {
        NombreModelo.insigniasDePrecision(NombreModelo.visible(nombreCompleto).insignias + NombreModelo.visible(id).insignias)
    }
    /// «org» en «org/modelo»: distingue dos modelos que se llaman igual.
    var proveedor: String? {
        nombreCompleto.contains("/") ? nombreCompleto.split(separator: "/").first.map(String.init) : nil
    }
}

public struct InstanciaBarra: Sendable, Equatable {
    public let nombre: String
    public let puerto: Int
    public let backend: Int
}

public enum CatalogoBarra {
    /// Lee el catálogo; lanza si no existe o no es un objeto JSON: sin catálogo
    /// no hay estado que mostrar y la cabecera debe enseñar el error.
    public static func leer(_ url: URL) throws -> [SpecBarra] {
        guard let datos = try? Data(contentsOf: url),
              let crudo = try? JSONSerialization.jsonObject(with: datos),
              let raiz = crudo as? [String: Any] else {
            throw ErrorCatalogoBarra.ilegible
        }
        let modelos = (raiz["modelos"] as? [String: Any]) ?? raiz
        var specs: [SpecBarra] = []
        for (id, valor) in modelos {
            guard let d = valor as? [String: Any], JSONBarra.booleano(d["ambiguo"]) != true else { continue }
            let compartido = d["compartido"] as? [String: Any]
            let puerto = JSONBarra.entero(compartido?["puerto"]) ?? JSONBarra.entero(d["puerto"])
            let servicio = JSONBarra.texto(compartido?["servicio"]) ?? JSONBarra.texto(d["servicio"])
            var plantilla: [String: ValorPlantillaBarra] = [:]
            for (clave, valor) in ((d["razonamiento_plantilla"] as? [String: Any])?["mapa"] as? [String: Any] ?? [:]) {
                if let texto = valor as? String { plantilla[clave] = .texto(texto) }
                else if let booleano = JSONBarra.booleano(valor) { plantilla[clave] = .booleano(booleano) }
                else if let numero = JSONBarra.doble(valor) { plantilla[clave] = .numero(numero) }
            }
            specs.append(SpecBarra(
                id: id,
                motor: JSONBarra.texto(d["motor"]),
                motorElegido: JSONBarra.texto(d["motor_elegido"]),
                puerto: puerto,
                servicio: servicio,
                contexto: JSONBarra.entero(d["contexto"]),
                contextoMax: JSONBarra.entero(d["contexto_max"]),
                vision: JSONBarra.booleano(d["vision"]) ?? false,
                pesosGib: JSONBarra.doble(d["pesos_gib"]),
                kvKibPorToken: JSONBarra.doble(d["kv_kib_por_token"]),
                razonamientoDefecto: JSONBarra.texto(d["razonamiento_defecto"]),
                razonamientoForzar: JSONBarra.booleano(d["razonamiento_forzar"]) ?? false,
                plantillaRazonamiento: plantilla,
                motores: (d["motores"] as? [String: Any]).map { $0.keys.sorted() } ?? [],
                medir: JSONBarra.booleano(d["medir"]) ?? true,
                tokSMedido: JSONBarra.doble(d["tok_s_medido"]),
                nombreCatalogo: JSONBarra.texto(d["nombre"]).flatMap { $0.isEmpty ? nil : $0 },
                sinMapear: (d["extra_args"] as? [Any])?.contains { ($0 as? String) == "--no-mmap" } ?? false,
                puertoFijo: JSONBarra.booleano(compartido?["puerto_fijo"] ?? d["puerto_fijo"]) ?? false,
                topePropioGib: MemoriaBarra.topePropio(d)
            ))
        }
        return specs.sorted { $0.id < $1.id }
    }

    /// Nombres únicos por fila: si dos modelos comparten nombre visible los separa la precisión
    /// («4 bits»), como en `NombreEndpoint`; si aún coinciden, su proveedor y, en último caso, el identificador.
    public static func nombres(_ specs: [SpecBarra]) -> [String: String] {
        let base = NombreModelo.nombresDeFilas(specs.map { ($0.id, $0.nombreVisible, $0.insigniasPrecision) })
        let conProveedor = separar(base, specs) { $0.proveedor }
        return separar(conProveedor, specs) { $0.id }
    }

    /// Añade `dato` solo a los nombres que se repiten.
    private static func separar(_ nombres: [String: String], _ specs: [SpecBarra],
                                con dato: (SpecBarra) -> String?) -> [String: String] {
        let conteo = Dictionary(nombres.values.map { ($0, 1) }, uniquingKeysWith: +)
        var resultado = nombres
        for spec in specs {
            guard let nombre = nombres[spec.id], conteo[nombre, default: 0] > 1, let dato = dato(spec) else { continue }
            resultado[spec.id] = "\(nombre) · \(dato)"
        }
        return resultado
    }

    /// Muestra traducida que permite comprobar la resolución del bundle propio.
    public static func textoMuestra(locale: Locale) -> String {
        TextosDeCatalogo.texto("barra.panel.etiqueta", valor: "barra.panel.etiqueta", tabla: "Localizable", en: .module, locale: locale)
    }
}

public enum ErrorCatalogoBarra: Error, Equatable {
    case ilegible
}

public enum InstanciasBarra {
    public static func leer(_ registro: URL) -> [InstanciaBarra] {
        ServidorGestor.vigentes(en: registro)
            .map { InstanciaBarra(nombre: $0.key, puerto: $0.value.puerto, backend: $0.value.motor) }
            .sorted { $0.nombre < $1.nombre }
    }
}

public enum MotoresBarra {
    /// Nombre presentable de un motor del catálogo.
    public static func nombre(_ clave: String?) -> String {
        guard let clave, !clave.isEmpty else { return TextosZona02e.t("barra.motor.sin-motor") }
        if clave == "externo" { return TextosZona02e.t("barra.motor.servidor-propio") }
        return NombreModelo.motorPresentable(clave) ?? clave
    }

    /// Etiquetas de razonamiento del menú; el nombre del nivel es la clave que
    /// coincide con su valor cuando existe (Hy4: «high»).
    public static func niveles(_ mapa: [String: ValorPlantillaBarra]) -> [NivelRazonamientoBarra] {
        let etiquetas = Self.etiquetas
        var vistos: [String] = []
        var resultado: [NivelRazonamientoBarra] = []
        for clave in ["off", "minimal", "low", "medium", "high", "xhigh"] {
            guard let valor = mapa[clave] else { continue }
            let claveValor = valor.clave
            if vistos.contains(claveValor) { continue }
            let nombreNivel: String
            if etiquetas[claveValor] != nil, mapa[claveValor]?.clave == claveValor {
                nombreNivel = claveValor
            } else {
                nombreNivel = clave
            }
            var etiqueta: String
            if case .booleano(true) = valor {
                etiqueta = TextosZona02e.t("barra.razonamiento.activado")
            } else {
                etiqueta = etiquetas[nombreNivel] ?? claveValor
            }
            if claveValor == "none" {
                etiqueta = TextosZona02e.t("barra.razonamiento.esfuerzo-cero")
            }
            vistos.append(claveValor)
            resultado.append(NivelRazonamientoBarra(clave: nombreNivel, etiqueta: etiqueta))
        }
        return resultado
    }

    private static var etiquetas: [String: String] {
        [
            "off": TextosZona02e.t("barra.razonamiento.sin-razonar"),
            "minimal": TextosZona02e.t("barra.razonamiento.minimo"),
            "low": TextosZona02e.t("barra.razonamiento.bajo"),
            "medium": TextosZona02e.t("barra.razonamiento.medio"),
            "high": TextosZona02e.t("barra.razonamiento.alto"),
            "xhigh": TextosZona02e.t("barra.razonamiento.maximo"),
        ]
    }

    /// El nivel en palabras, sin saber qué modelo lo usa.
    static func etiquetaNivel(_ clave: String) -> String {
        clave == "auto" ? TextosZona02e.t("barra.razonamiento.auto") : etiquetas[clave] ?? clave
    }

    public static func etiquetaNivel(_ niveles: [NivelRazonamientoBarra], clave: String) -> String {
        if clave == "auto" { return TextosZona02e.t("barra.razonamiento.auto") }
        return niveles.first { $0.clave == clave }?.etiqueta ?? clave
    }

    public static func nombresHarness(_ clave: String, home: URL) -> String {
        switch clave {
        case "mcode": return "MiniMax Code · OpenCode"
        case "omp": return "OMP"
        case "gentle-shell": return "Gentle Shell"
        case "programar": return "Hermes"
        case "dsh": return "DeepSeek Harness"
        case "studio": return EquipoRemoto.nombreVisible(hogar: home)
        default: return clave
        }
    }
}
