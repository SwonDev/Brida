//
//  PerfilesRespaldoBrida.swift — los perfiles de inferencia del servicio, de ida y vuelta a la copia de seguridad
//

import Foundation

extension PerfilInferenciaRespaldo {
    /// El perfil que la persona tiene guardado para un modelo.
    public init(_ fila: FilaPerfilInferencia) {
        self.init(id: fila.id, motor: fila.motor, perfil: fila.perfil, activo: fila.activo)
    }

    /// El de un modelo que ya no está aquí.
    public init(_ suelto: PerfilSinModelo) {
        self.init(id: suelto.id, motor: suelto.perfil.motor, perfil: suelto.perfil, activo: false)
    }

    private init(id: String, motor: String, perfil: PerfilInferenciaBrida, activo: Bool) {
        self.init(modeloId: id, motor: motor, temperatura: perfil.temperatura, topP: perfil.topP, topK: perfil.topK,
                  penalizacionRepeticion: perfil.repeticion, contexto: perfil.contexto, maxTokens: perfil.maxTokens,
                  promptSistema: perfil.sistema, plantillaChat: perfil.plantilla, completo: perfil, activo: activo)
    }

    /// Lo que se guarda en este Mac para `fila`. El motor y el contexto del modelo son los de aquí, que pueden ser otros: el
    /// contexto, la salida y el muestreo se quedan en lo que admite, o el servicio rechazaría el perfil. Una copia anterior a
    /// la v4 no trae el perfil entero, y lo que le falta sale del que hay.
    public func perfil(para fila: FilaPerfilInferencia, limites: LimitesMotorPerfil?) -> PerfilInferenciaBrida {
        var perfil = completo ?? fila.perfil
        if completo == nil {
            perfil.origen = "manual"
            perfil.temperatura = temperatura ?? perfil.temperatura
            perfil.topP = topP ?? perfil.topP
            perfil.topK = topK ?? perfil.topK
            perfil.repeticion = penalizacionRepeticion ?? perfil.repeticion
            perfil.contexto = contexto ?? perfil.contexto
            perfil.maxTokens = maxTokens ?? perfil.maxTokens
            perfil.sistema = promptSistema ?? perfil.sistema
            perfil.plantilla = plantillaChat ?? perfil.plantilla
        }
        perfil.motor = fila.perfil.motor
        perfil.contextoModelo = fila.perfil.contextoModelo
        if let limites { perfil.acotar(a: limites) }
        perfil.contexto = min(perfil.contexto, fila.perfil.contextoModelo)
        perfil.maxTokens = min(perfil.maxTokens, perfil.contexto)
        return perfil
    }
}

extension PerfilInferenciaBrida {
    /// Cada valor, dentro del rango del motor; lo que el motor no admite, en su valor neutro.
    fileprivate mutating func acotar(a limites: LimitesMotorPerfil) {
        func dentro(_ valor: Double, _ rango: RangoPerfilBrida) -> Double { max(rango.min, min(rango.max, valor)) }
        func dentro(_ valor: Int, _ rango: RangoPerfilBrida) -> Int { Int(dentro(Double(valor), rango)) }
        temperatura = dentro(temperatura, limites.temperatura)
        topP = dentro(topP, limites.topP)
        topK = limites.admiteTopK ? dentro(topK, limites.topK) : 0
        repeticion = limites.admiteRepeticion ? dentro(repeticion, limites.repeticion) : 1
        minP = limites.admiteMinP ? dentro(minP, limites.minP) : 0
        semilla = limites.admiteSemilla ? dentro(semilla, limites.semilla) : -1
        presencia = limites.admitePenalizaciones ? dentro(presencia, limites.presencia) : 0
        frecuencia = limites.admitePenalizaciones ? dentro(frecuencia, limites.frecuencia) : 0
        contexto = dentro(contexto, limites.contexto)
        maxTokens = dentro(maxTokens, limites.maxTokens)
    }
}
