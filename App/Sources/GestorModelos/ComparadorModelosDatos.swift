//
//  ComparadorModelosDatos.swift — modelo puro del comparador
//
//  Cada columna conserva solo lo que publica el backend o lo que ya está en
//  el inventario. Lo que falta se dice «sin dato»; nunca se deduce ni se
//  rellena con una cifra inventada.
//

import Foundation
import GestorModelosCore

public enum OrigenComparador: String, Codable, Sendable, CaseIterable {
    case inventario, hf, civitai

    public var titulo: String {
        switch self {
        case .inventario: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.021")
        case .hf: return "Hugging Face"
        case .civitai: return "Civitai"
        }
    }
}

public enum CampoComparador: String, Sendable, CaseIterable {
    case modalidad, parametros, cuantizacion, tamano, contexto, licencia
    case motor, instalado, memoria, ram, benchmark, fecha, guardia

    public var titulo: String {
        switch self {
        case .modalidad: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.017")
        case .parametros: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.002")
        case .cuantizacion: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.003")
        case .tamano: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.001")
        case .contexto: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.018")
        case .licencia: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.019")
        case .motor: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.010")
        case .instalado: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.004")
        case .memoria: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.005")
        case .ram: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.011")
        case .benchmark: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.012")
        case .fecha: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.006")
        case .guardia: return TextosZona02a.t("zona02a.comparadormodelosdatosswift.007")
        }
    }
}

public struct ComparadorModelo: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let nombre: String
    public let origen: OrigenComparador
    public let modalidad: String?
    public let parametros: String?
    public let cuantizacion: String?
    public let tamanoBytes: Int?
    public let contexto: String?
    public let licencia: String?
    public let motorRecomendado: String?
    public let motorInstalado: Bool?
    public let memoriaEstimadaGib: Double?
    public let ramTotalGib: Double?
    public let benchmarkTokS: Double?
    public let benchmarkFecha: String?
    public let veredictoGuardia: String?

    public init(id: String, nombre: String, origen: OrigenComparador,
                modalidad: String? = nil, parametros: String? = nil,
                cuantizacion: String? = nil, tamanoBytes: Int? = nil, contexto: String? = nil,
                licencia: String? = nil, motorRecomendado: String? = nil,
                motorInstalado: Bool? = nil, memoriaEstimadaGib: Double? = nil,
                ramTotalGib: Double? = nil, benchmarkTokS: Double? = nil,
                benchmarkFecha: String? = nil, veredictoGuardia: String? = nil) {
        self.id = id
        self.nombre = nombre
        self.origen = origen
        self.modalidad = modalidad
        self.parametros = parametros
        self.cuantizacion = cuantizacion
        self.tamanoBytes = tamanoBytes
        self.contexto = contexto
        self.licencia = licencia
        self.motorRecomendado = motorRecomendado
        self.motorInstalado = motorInstalado
        self.memoriaEstimadaGib = memoriaEstimadaGib
        self.ramTotalGib = ramTotalGib
        self.benchmarkTokS = benchmarkTokS
        self.benchmarkFecha = benchmarkFecha
        self.veredictoGuardia = veredictoGuardia
    }

    /// Valor visible de cada campo, con el texto único «sin dato».
    public func texto(_ campo: CampoComparador) -> String {
        switch campo {
        case .modalidad: return modalidad ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.008")
        case .parametros: return parametros ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .cuantizacion: return cuantizacion ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .tamano: return tamanoBytes.map(FormatoNumeros.bytes) ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .contexto: return contexto ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .licencia: return licencia ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .motor: return motorRecomendado ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .instalado:
            guard let motorInstalado else { return TextosZona02a.t("zona02a.comparadormodelosdatosswift.013") }
            return motorInstalado ? TextosZona02a.t("zona02a.comparadormodelosdatosswift.020") : TextosZona02a.t("zona02a.comparadormodelosdatosswift.009")
        case .memoria: return memoriaEstimadaGib.map(FormatoNumeros.gib) ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .ram: return ramTotalGib.map(FormatoNumeros.gib) ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .benchmark: return benchmarkTokS.map(FormatoNumeros.tokS) ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .fecha: return benchmarkFecha.map(FormatoNumeros.fecha(texto:)) ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        case .guardia: return veredictoGuardia ?? TextosZona02a.t("zona02a.comparadormodelosdatosswift.013")
        }
    }

    /// `true` si el campo trae un dato propio; lo ausente se pinta «sin dato»
    /// y no participa en las diferencias entre columnas.
    public func tieneDato(_ campo: CampoComparador) -> Bool {
        switch campo {
        case .modalidad: return modalidad != nil
        case .parametros: return parametros != nil
        case .cuantizacion: return cuantizacion != nil
        case .tamano: return tamanoBytes != nil
        case .contexto: return contexto != nil
        case .licencia: return licencia != nil
        case .motor: return motorRecomendado != nil
        case .instalado: return motorInstalado != nil
        case .memoria: return memoriaEstimadaGib != nil
        case .ram: return ramTotalGib != nil
        case .benchmark: return benchmarkTokS != nil
        case .fecha: return benchmarkFecha != nil
        case .guardia: return veredictoGuardia != nil
        }
    }

    /// Fracción de la memoria del Mac, solo cuando ambas cifras existen.
    public var fraccionMemoria: Double? {
        guard let memoriaEstimadaGib, let ramTotalGib, ramTotalGib > 0 else { return nil }
        return memoriaEstimadaGib / ramTotalGib
    }
}

public enum ComparadorDatos {
    public static let campos: [CampoComparador] = CampoComparador.allCases

    /// Campos con valores distintos entre sí. «sin dato» nunca cuenta como
    /// diferencia: su ausencia ya está dicha en la columna.
    /// Si la columna lleva la marca de valor distinto: lo que falta no difiere de nada.
    static func esDistinto(_ modelo: ComparadorModelo, _ campo: CampoComparador, entre diferencias: Set<CampoComparador>) -> Bool {
        diferencias.contains(campo) && modelo.tieneDato(campo)
    }

    public static func diferencias(_ modelos: [ComparadorModelo]) -> Set<CampoComparador> {
        guard modelos.count > 1 else { return [] }
        var salida: Set<CampoComparador> = []
        for campo in campos {
            let valores = Set(modelos.compactMap { modelo -> String? in
                guard modelo.tieneDato(campo) else { return nil }
                return modelo.texto(campo)
            })
            if valores.count > 1 { salida.insert(campo) }
        }
        return salida
    }

    /// Construye una columna desde una fila del Inventario.
    public static func desdeFila(
        _ fila: FilaModelo, ramTotalGib: Double?, guardia: RespuestaPreverMemoria?
    ) -> ComparadorModelo {
        let modelo = fila.modelo
        let veredicto = veredicto(guardia, modelo: modelo.id)
        return ComparadorModelo(
            id: modelo.id, nombre: PresentacionEvento.nombreDeModelo(nombre: modelo.nombre, id: modelo.id), origen: .inventario,
            modalidad: modalidadTexto(modelo.vision ? "multimodal" : "texto"),
            parametros: nil,
            cuantizacion: nil,
            contexto: modelo.contextoVisible,
            licencia: nil,
            motorRecomendado: modelo.motorElegido ?? modelo.motor,
            motorInstalado: true,
            memoriaEstimadaGib: modelo.ramGib,
            ramTotalGib: ramTotalGib,
            benchmarkTokS: fila.resumen.publicado?.tokS,
            benchmarkFecha: fila.resumen.publicado?.fecha,
            veredictoGuardia: veredicto)
    }

    /// Construye una columna desde un ítem de HF o Civitai.
    public static func desdeItem(
        _ item: ItemCatalogo, proveedor: ProveedorCatalogo,
        ramTotalGib: Double?, guardia: RespuestaPreverMemoria?
    ) -> ComparadorModelo {
        let origen: OrigenComparador = proveedor == .hf ? .hf : .civitai
        return ComparadorModelo(
            id: item.id, nombre: item.nombre ?? item.id, origen: origen,
            modalidad: modalidadTexto(item.modalidad),
            parametros: PresentacionHF.parametrosTexto(item.parametrosHF),
            cuantizacion: item.cuantizaciones.isEmpty
                ? (item.formatos.isEmpty ? nil : item.formatos.joined(separator: ", "))
                : item.cuantizaciones.joined(separator: ", "),
            tamanoBytes: item.bytesTotal,
            contexto: item.ggufContextLength.map(FormatoNumeros.contexto),
            licencia: item.licenciaHf,
            motorRecomendado: motorRecomendado(item),
            motorInstalado: item.instaladoItem,
            memoriaEstimadaGib: nil,
            ramTotalGib: ramTotalGib,
            benchmarkTokS: nil,
            benchmarkFecha: nil,
            veredictoGuardia: veredicto(guardia, modelo: item.id))
    }

    /// Misma regla explicable que la ficha HF: formatos y librería publicados.
    public static func motorRecomendado(_ item: ItemCatalogo) -> String? {
        if item.formatos.contains(where: { $0.uppercased().contains("GGUF") }) {
            return TextosZona02a.t("zona02a.comparadormodelosdatosswift.014")
        }
        if let libreria = item.libraryName, !libreria.isEmpty { return TextosZona02a.t("zona02a.comparadormodelosdatosswift.015", String(describing: (libreria))) }
        return nil
    }

    /// Solo el veredicto de una guardia ya pedida para ese mismo modelo.
    public static func veredicto(_ guardia: RespuestaPreverMemoria?, modelo: String) -> String? {
        guard let guardia, guardia.modelo == modelo else { return nil }
        return guardia.evaluaciones.first(where: { $0.configurado == true })?.veredicto
            ?? guardia.evaluaciones.first?.veredicto
    }

    private static func modalidadTexto(_ valor: String?) -> String? {
        guard let valor, !valor.isEmpty else { return nil }
        return PresentacionModalidad.titulo(valor)
    }
}
