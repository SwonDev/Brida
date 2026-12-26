import GestorModelosCore
import SwiftUI

enum ResolucionFichaRecomendacion {
    enum Resultado: Equatable {
        case recomendada(CandidatoRecomendacion)
        case encaje(cabe: Bool?, motivo: String?)
        case errorCache(String)
        case cargando
        case sinDato
    }

    static func resolver(repo: String?, formatos: [String], cuantizaciones: [String], candidatos: [CandidatoRecomendacion],
                         encaje: Bool?, motivoEncaje: String?, errorCache: String? = nil,
                         cacheCargando: Bool = false) -> Resultado {
        guard let candidato = candidato(repo: repo, formatos: formatos, cuantizaciones: cuantizaciones,
                                        candidatos: candidatos) else {
            let motivo = texto(motivoEncaje)
            if encaje != nil || motivo != nil { return .encaje(cabe: encaje, motivo: motivo) }
            if let errorCache = texto(errorCache) { return .errorCache(errorCache) }
            if cacheCargando { return .cargando }
            return .sinDato
        }
        return .recomendada(candidato)
    }

    static func errorCache(_ fase: FaseSeccion) -> String? {
        guard case let .error(mensaje) = fase else { return nil }
        return texto(mensaje)
    }

    static func candidato(repo: String?, formatos: [String], cuantizaciones: [String],
                          candidatos: [CandidatoRecomendacion]) -> CandidatoRecomendacion? {
        guard let repo = texto(repo) else { return nil }
        let clave = IdentidadModeloRecomendados.clave(repo)
        let formatosItem = Set(formatos.map(IdentidadModeloRecomendados.clave).filter { !$0.isEmpty })
        let cuantizacionesItem = Set(cuantizaciones.map(IdentidadModeloRecomendados.clave).filter { !$0.isEmpty })
        let coincidencias = candidatos.filter {
            guard IdentidadModeloRecomendados.clave($0.repo) == clave, let formato = texto($0.formato) else { return false }
            let formatoValido = formatosItem.isEmpty || formatosItem.contains(IdentidadModeloRecomendados.clave(formato))
            let cuantizacionValida = cuantizacionesItem.isEmpty
                || texto($0.cuantizacion).map { cuantizacionesItem.contains(IdentidadModeloRecomendados.clave($0)) } == true
            return formatoValido && cuantizacionValida
        }
        return coincidencias.count == 1 ? coincidencias[0] : nil
    }

    static func motivo(_ candidato: CandidatoRecomendacion) -> String? { texto(candidato.porQue) ?? texto(candidato.motivo) }
    private static func texto(_ valor: String?) -> String? {
        guard let valor = valor?.trimmingCharacters(in: .whitespacesAndNewlines), !valor.isEmpty else { return nil }
        return valor
    }
}

struct ResumenRecomendacionFicha: View {
    let repo: String?
    var formatos: [String] = []
    var cuantizaciones: [String] = []
    let candidatos: [CandidatoRecomendacion]
    var errorCache: String? = nil
    var cacheCargando = false
    var cabeAhora: Bool? = nil
    var compatibilidadMotivo: String? = nil

    private var resultado: ResolucionFichaRecomendacion.Resultado {
        ResolucionFichaRecomendacion.resolver(repo: repo, formatos: formatos, cuantizaciones: cuantizaciones,
                                               candidatos: candidatos, encaje: cabeAhora, motivoEncaje: compatibilidadMotivo,
                                               errorCache: errorCache, cacheCargando: cacheCargando)
    }

    var body: some View {
        Group {
            switch resultado {
            case let .recomendada(candidato):
                bloque(TextosZona02d.t("ficha-catalogo.recomendado"), motivo: ResolucionFichaRecomendacion.motivo(candidato),
                       motivoSiFalta: TextosZona02d.t("ficha-catalogo.recomendacion-sin-razon"),
                       aviso: VistaRecomendados.avisoLicenciaLegible(candidato.avisoLicencia))
            case let .encaje(cabe, motivo):
                let titulo: String = switch cabe {
                case true: TextosZona02d.t("ficha-catalogo.cabe")
                case false: TextosZona02d.t("ficha-catalogo.no-cabe")
                case nil: TextosZona02d.t("ficha-catalogo.encaje-sin-evaluar")
                }
                bloque(titulo, motivo: motivo, motivoSiFalta: TextosZona02d.t("ficha-catalogo.catalogo-sin-razon"))
            // Sin una recomendación de este modelo no hay nada que contar: la sección está en la barra lateral.
            case .errorCache, .cargando, .sinDato:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func bloque(_ titulo: String, motivo: String?, motivoSiFalta: String? = nil, aviso: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(titulo).font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis)
            if let motivo { Text(verbatim: motivo).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true) }
            else if let motivoSiFalta { Text(motivoSiFalta).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true) }
            if let aviso {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                    Text(verbatim: aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
