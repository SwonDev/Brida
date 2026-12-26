//
//  VistaRecomendados+Senales.swift — línea «por qué» de cada recomendación
//
//  Cada candidato lleva una frase por fuente disponible, en lenguaje claro y sin
//  recalcular pesos: los pesos y la frescura son los que publica el backend. Una
//  señal de más de 30 días de antigüedad se atenúa y se marca «Antigua»; si no
//  hay fecha, «Fecha no disponible». Las señales se leen de la caché local del
//  backend (sin red); si de verdad no hay, la fila lo dice con precisión en vez
//  de inventar una cifra o decir «Sin dato». Iconos por fuente (catálogo Brida):
//  tendencia HF → me gusta (likes/tendencia), actividad del motor → reloj,
//  menciones en X → mensaje. «leaderboard» nunca tiene fuente: cae en el fallback
//  informativo.
//
import GestorModelosCore
import SwiftUI

extension VistaRecomendados {
    /// Texto exacto cuando la lectura local no encontró señales. No es «sin
    /// dato»: la distinción importa para no dar por ausente lo que sí puede
    /// leerse de las cachés del backend.
    static var textoSinSenales: String { TextosZona02d.t("recomendados.sin-senales") }

    /// Línea «por qué» de la fila de un candidato: una frase por señal.
    @ViewBuilder
    func porQue(_ candidato: CandidatoRecomendacion) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let linea = lineaPorQue(candidato) {
                Text(verbatim: linea)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosZona02d.t("recomendados.por-que", "\(linea)"))
                if let senales = candidato.senales, !senales.isEmpty {
                    filaSenales(senales)
                }
            } else if candidato.a32K != nil || candidato.evaluaciones != nil {
                Text(TextosZona02d.t("recomendados.senales-datos-locales"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            } else {
                Text(Self.textoSinSenales)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .tooltipBrida(TextosZona02d.t("recomendados.sin-senales-ayuda"))
                    .accessibilityLabel(Self.textoSinSenales)
            }

            if let capacidad = candidato.a32K {
                Text(Self.resumen32K(capacidad))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let evaluaciones = candidato.evaluaciones {
                Text(Self.resumenEvaluaciones(evaluaciones))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                detalleEvaluaciones(evaluaciones)
            }
        }
    }

    /// Línea «por qué». Si el backend ya la compuso, se usa tal cual; si no, se
    /// compone aquí con las señales, la capacidad a 32K y las menciones, sin
    /// recalcular pesos ni inventar cifras.
    func lineaPorQue(_ candidato: CandidatoRecomendacion) -> String? {
        if let propio = Self.textoUtil(candidato.porQue) { return propio }
        var partes: [String] = (candidato.senales ?? []).map(fraseDe)
        if let capacidad = candidato.a32K, let cabe = capacidad.cabe {
            let contexto = capacidad.contexto.map(FormatoNumeros.contexto) ?? "32K"
            partes.append(cabe ? TextosZona02d.t("recomendados.cabe-a", "\(contexto)") : TextosZona02d.t("recomendados.no-cabe-a", "\(contexto)"))
        }
        if let evaluaciones = candidato.evaluaciones, evaluaciones.cantidadResultados > 0 {
            partes.append(TextosZona02d.cantidad(
                evaluaciones.cantidadVerificada,
                uno: "recomendados.evaluacion-verificada-uno",
                varios: "recomendados.evaluacion-verificada-otros"))
        }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }

    private func filaSenales(_ senales: [SenalRecomendacion]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            ForEach(Array(senales.enumerated()), id: \.offset) { indice, senal in
                fragmentoSenal(senal)
                if indice < senales.count - 1 {
                    Text("·")
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(textoDePorQue(senales))
    }

    @ViewBuilder
    private func detalleEvaluaciones(_ evaluaciones: EvaluacionesRecomendacion) -> some View {
        let resultados = Array((evaluaciones.resultados ?? []).prefix(20))
        if !resultados.isEmpty {
            DesplegableBrida(TextosZona02d.t("recomendados.ver-evaluaciones")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    if evaluaciones.propio == true {
                        Text(TextosZona02d.t("recomendados.evaluaciones-autodeclaradas"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    ForEach(Array(resultados.enumerated()), id: \.offset) { indice, resultado in
                        VStack(alignment: .leading, spacing: 2) {
                            let nombre = [resultado.dataset, resultado.tarea]
                                .compactMap { TextoBackendSaneado.linea($0, maximoCaracteres: 180) }
                                .joined(separator: " · ")
                            Text(verbatim: nombre.isEmpty ? TextosZona02d.t("recomendados.evaluacion-numero", "\(indice + 1)") : nombre)
                                .font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                            Text(textoEvaluacion(resultado))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            if let fuente = TextoBackendSaneado.linea(resultado.fuenteNombre, maximoCaracteres: 180) {
                                Text(verbatim: fuente)
                                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            }
                        }
                    }
                    if (evaluaciones.resultados?.count ?? 0) > resultados.count {
                        Text(TextosZona02d.t("recomendados.mas-evaluaciones"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Estilo.espacioControl)
            }
        }
    }

    private func textoEvaluacion(_ resultado: ResultadoEvaluacionRecomendacion) -> String {
        var partes: [String] = []
        if let valor = resultado.valor {
            partes.append(FormatoNumeros.decimal(valor, fraccion: 0...2))
        }
        partes.append(resultado.verificado == true ? TextosZona02d.t("recomendados.evaluacion-verificada") : TextosZona02d.t("recomendados.evaluacion-autodeclarada"))
        return partes.joined(separator: " · ")
    }

    static func textoUtil(_ texto: String?) -> String? {
        TextoBackendSaneado.linea(texto, maximoCaracteres: 1_000)
    }

    static func resumen32K(_ capacidad: CapacidadRecomendacion32K) -> String {
        let contexto = capacidad.contexto.map(FormatoNumeros.contexto) ?? "32K"
        let veredicto: String
        switch capacidad.cabe {
        case true: veredicto = TextosZona02d.t("recomendados.cabe")
        case false: veredicto = TextosZona02d.t("semantica.no-cabe")
        case nil: veredicto = TextosZona02d.t("recomendados.sin-veredicto")
        }
        var partes = [TextosZona02d.t("recomendados.a-contexto", "\(contexto)", "\(veredicto)")]
        if let memoria = capacidad.memoriaGib { partes.append(TextosZona02d.t("recomendados.de-memoria", "\(FormatoNumeros.gib(memoria))")) }
        if let margen = capacidad.margenGib { partes.append(TextosZona02d.t("recomendados.margen", "\(FormatoNumeros.gib(margen))")) }
        return partes.joined(separator: " · ")
    }

    static func resumenEvaluaciones(_ evaluaciones: EvaluacionesRecomendacion) -> String {
        let verificacion = TextosZona02d.cantidad(
            evaluaciones.cantidadVerificada,
            uno: "recomendados.verificada-uno",
            varios: "recomendados.verificada-otros")
        return TextosZona02d.t(
            "recomendados.resumen-evaluaciones",
            FormatoNumeros.entero(evaluaciones.cantidadResultados),
            verificacion)
    }

    /// Una señal: icono + frase clara + marca de antigüedad.
    private func fragmentoSenal(_ senal: SenalRecomendacion) -> some View {
        let antigua = (senal.edadDias ?? -1) > 30 || senal.frescura == "antigua"
        let sinFecha = senal.fecha == nil || senal.fecha?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            IconoPixel(iconoDe(senal))
                .foregroundStyle(Estilo.textoSecundario)
                .accessibilityHidden(true)
            Text(fraseDe(senal))
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
            Text(marcadorDe(senal, antigua: antigua, sinFecha: sinFecha))
                .font(Estilo.procedencia)
                .foregroundStyle(antigua ? Estilo.estadoTrabajando : Estilo.textoSecundario)
                .accessibilityHidden(true)
        }
        .tooltipBrida(Self.tooltipDe(senal))
    }

    private func marcadorDe(_ senal: SenalRecomendacion, antigua: Bool, sinFecha: Bool) -> String {
        if antigua { return TextosZona02d.t("recomendados.marca-antigua") }
        if sinFecha { return TextosZona02d.t("recomendados.marca-sin-fecha") }
        return ""
    }

    private func iconoDe(_ senal: SenalRecomendacion) -> IconoBrida {
        switch senal.fuente {
        case "hf": return .meGusta
        case "release": return .actividad
        case "x": return .asistente
        default: return .informacion
        }
    }

    private func fraseDe(_ senal: SenalRecomendacion) -> String {
        switch senal.fuente {
        case "hf":
            return TextosZona02d.t("recomendados.tendencia-hf")
        case "release":
            let sinFecha = senal.fecha == nil || senal.fecha?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
            return sinFecha ? TextosZona02d.t("recomendados.actividad-motor") : TextosZona02d.t("recomendados.motor-activo", "\(antiguedad(senal))")
        case "x":
            return Self.menciones(senal)
        default:
            let fuente = TextoBackendSaneado.linea(senal.fuente, maximoCaracteres: 80)
                ?? TextosZona02d.t("recomendados.sin-etiqueta")
            return TextosZona02d.t("recomendados.fuente", fuente)
        }
    }

    /// «hace 1 día» a partir de la fecha del backend; si no se puede interpretar,
    /// cae a edad_dias tal cual o a «hoy».
    private func antiguedad(_ senal: SenalRecomendacion) -> String {
        if let fecha = senal.fecha, let creada = FormatoNumeros.parsearFecha(fecha) {
            return MarcaFrescura.antiguedad(creada)
        }
        if let edad = senal.edadDias {
            return edad < 1 ? TextosZona02d.t("recomendados.hoy") : TextosZona02d.t("recomendados.hace-dias", "\(FormatoNumeros.decimal(edad, fraccion: 0...1))")
        }
        return TextosZona02d.t("recomendados.hoy")
    }

    /// «3 menciones en X»; sin la cuenta del servicio, «Menciones en X».
    static func menciones(_ senal: SenalRecomendacion) -> String {
        senal.menciones.map { TextosZona02d.t("recomendados.menciones-x-cuenta", "\($0)") }
            ?? TextosZona02d.t("recomendados.menciones-x")
    }

    static func tooltipDe(_ senal: SenalRecomendacion) -> String {
        var partes: [String] = [TextosZona02d.t("recomendados.fuente-minuscula", "\(senal.fuente)")]
        if let peso = senal.peso {
            partes.append(TextosZona02d.t("recomendados.peso", "\(FormatoNumeros.decimal(peso, fraccion: 0...3))"))
        }
        if let fecha = TextoBackendSaneado.linea(senal.fecha.map { FormatoNumeros.fecha(texto: $0) }, maximoCaracteres: 100) {
            partes.append(TextosZona02d.t("recomendados.fecha", "\(fecha)"))
        }
        if let frescura = TextoBackendSaneado.linea(senal.frescura, maximoCaracteres: 80) {
            partes.append(TextosZona02d.t("recomendados.frescura", "\(frescura)"))
        }
        if let procedencia = TextoBackendSaneado.linea(senal.procedencia, maximoCaracteres: 200) {
            partes.append(procedencia)
        }
        if let resumen = TextoBackendSaneado.linea(senal.resumen, maximoCaracteres: 300) {
            partes.append(resumen)
        }
        return partes.joined(separator: " · ")
    }

    private func textoDePorQue(_ senales: [SenalRecomendacion]) -> String {
        senales.map { fraseDe($0) }.joined(separator: " · ")
    }
}
