//
//  SemanticaEstadoPresentacion.swift — frescura, cobertura y reindexado del índice
//
//  Todo lo que se muestra sale de lo que el servicio publica (`artefactos
//  estado` / `artefactos indexar`): una marca temporal ausente se lee
//  «Sin dato» y un índice sin construir, «Sin preparar». El servicio lo pone
//  al día solo con el Mac en reposo; desde la app, solo el botón. Ninguna
//  consulta de búsqueda arranca un indexado.
//

import Foundation
import GestorModelosCore
import Observation
import SwiftUI

enum FaseEstadoIndice: Sendable, Equatable {
    case inicial
    case cargando
    case listo
    case error(String)
}

/// Estado del panel «Índice de búsqueda» de la sección Semántica.
///
/// Vive en la vista, como `AlmacenServicios` en Uso: la apertura de la
/// sección lee el estado real y el botón es la única acción que
/// muta el índice desde la app. `AlmacenApp` no guarda nada de esto; el contrato no lo
/// publica y en la app no se inventa estado.
@Observable
@MainActor
final class EstadoIndiceSemantico {
    private let cliente: BackendCliente

    /// Cadencia del sondeo del indexado en curso; las pruebas la acortan.
    var intervaloSondeo: Duration = .seconds(1)
    /// Número máximo de sondeos del indexado en curso (mismo criterio que la Galería).
    var intentosSondeo = 60

    private(set) var fase: FaseEstadoIndice = .inicial
    private(set) var estado: RespuestaEstadoArtefactos?
    private(set) var marca: MarcaFrescura?
    var reindexando = false
    var mensaje: String?
    var mensajeEsError = false

    init(cliente: BackendCliente = BackendCliente()) {
        self.cliente = cliente
    }

    /// Lee el estado real que publica el servicio. Un fallo deja la causa
    /// legible; nunca se rellena con marcas ni coberturas inventadas.
    func cargar() async {
        if estado == nil { fase = .cargando }
        do {
            let respuesta = try await cliente.estadoArtefactos()
            if respuesta.estado == "error" {
                fase = .error(Self.mensajeDeError(respuesta.error))
                return
            }
            estado = respuesta
            marca = Self.marcaDe(respuesta)
            fase = .listo
        } catch {
            fase = .error(TextosZona02c.t("indice.error-leer", AlmacenApp.texto(error)))
        }
    }

    /// Acción explícita de la persona: inicia el indexado en las raíces
    /// configuradas y sigue su estado en curso. Los conteos del arranque no se
    /// citan: el servicio los publica cuando el trabajo progresa.
    func reindexar() async {
        guard !reindexando else { return }
        reindexando = true
        defer { reindexando = false }
        mensaje = nil
        mensajeEsError = false
        do {
            let respuesta = try await cliente.indexarArtefactos(
                EntradaIndexarArtefactos(raices: nil, modeloEmbed: nil))
            if respuesta.estado == "error" {
                mensaje = Self.mensajeDeError(respuesta.error)
                mensajeEsError = true
                await cargar()
                return
            }
            mensaje = TextosZona02c.t("indice.indexado-iniciado")
            for _ in 0..<intentosSondeo {
                await cargar()
                guard estado?.trabajando == true else { break }
                try? await Task.sleep(for: intervaloSondeo)
            }
            if estado?.trabajando != true {
                mensaje = TextosZona02c.t("indice.al-dia", PresentacionIndiceSemantico.cobertura(estado))
            }
        } catch {
            mensaje = TextosZona02c.t("indice.error-iniciar", AlmacenApp.texto(error))
            mensajeEsError = true
        }
    }

    /// La marca sale solo de la marca temporal publicada; sin ella no hay marca.
    static func marcaDe(_ respuesta: RespuestaEstadoArtefactos) -> MarcaFrescura? {
        guard let actualizado = respuesta.comprobado ?? respuesta.actualizado,
              actualizado >= MarcaFrescura.primeraMarcaAdmisible.timeIntervalSince1970 else {
            return nil
        }
        return MarcaFrescura(capturado: Date(timeIntervalSince1970: actualizado),
                             fuente: TextosZona02c.t("indice.fuente"), tipo: .archivoGuardado)
    }

    static func mensajeDeError(_ error: ErrorContrato) -> String {
        if case let .fallo(_, mensaje) = error { return mensaje }
        return TextosZona02c.t("indice.error-servicio")
    }
}

/// Presentación del índice: frescura, cobertura y disponibilidad de modelos.
/// Cada frase sale de un dato del contrato; lo que no consta se lee «Sin dato».
enum PresentacionIndiceSemantico {
    /// Frescura del índice: solo de la marca temporal que publica el servicio.
    /// Sin dato no se inventa ninguna hora; sin índice se dice «Sin indexar».
    static func frescura(_ estado: RespuestaEstadoArtefactos?, ahora: Date = Date()) -> String {
        guard let estado else { return FormatoNumeros.textoCatalogo("formato.sinDato") }
        if estado.estadoIndice == "sin_indice" { return TextosZona02c.t("indice.sin-indexar") }
        guard let actualizado = estado.comprobado ?? estado.actualizado,
              actualizado >= MarcaFrescura.primeraMarcaAdmisible.timeIntervalSince1970 else { return FormatoNumeros.textoCatalogo("formato.sinDato") }
        let fecha = Date(timeIntervalSince1970: actualizado)
        let marca = MarcaFrescura(capturado: fecha, fuente: TextosZona02c.t("indice.fuente"), tipo: .archivoGuardado)
        return "\(marca.resumen(ahora: ahora)) · \(fechaFormateada(fecha))"
    }

    /// Cuántos archivos se pueden buscar; por qué falta alguno lo dicen `problemas`.
    static func cobertura(_ estado: RespuestaEstadoArtefactos?) -> String {
        guard let estado, let archivos = estado.archivos else { return FormatoNumeros.textoCatalogo("formato.sinDato") }
        if archivos.total == 0 { return TextosZona02c.t("indice.vacio") }
        return TextosZona02c.t("indice.cobertura", FormatoNumeros.entero(archivos.indexados), FormatoNumeros.archivos(archivos.total))
    }

    /// El modelo con el que se busca. Uno que no está instalado no es un fallo y no se nombra.
    static func modelo(_ estado: RespuestaEstadoArtefactos?) -> String? {
        guard let modelos = estado?.modelosDisponibles, !modelos.isEmpty else { return nil }
        let listos = modelos.filter(\.disponible)
        guard let elegido = listos.first(where: { $0.id == estado?.modeloEmbed }) ?? listos.first else {
            return nil
        }
        return elegido.nombre
    }

    /// Con qué se busca y que se pone al día sola; sin modelo no puede, y se dice cuál hace falta.
    static func conQueBusca(_ estado: RespuestaEstadoArtefactos?) -> String {
        let solo = TextosZona02c.t("indice.solo")
        if let modelo = modelo(estado) { return TextosZona02c.t("indice.modelo", modelo) + " " + solo }
        guard let falta = estado?.modelosDisponibles.first else { return solo }
        return TextosZona02c.t("indice.sin-modelo", falta.nombre)
    }

    /// Una frase por causa y si volver a probar puede arreglarlo. Con un servicio anterior solo se sabe cuántos son.
    static func problemas(_ estado: RespuestaEstadoArtefactos?) -> (frases: [String], reintentable: Bool) {
        if let problemas = estado?.problemas {
            return (problemas.map(\.texto), problemas.contains(where: \.reintentable))
        }
        let conError = estado?.archivos?.conError ?? 0
        return conError > 0 ? ([TextosZona02c.t("indice.con-error", FormatoNumeros.archivos(conError))], true) : ([], false)
    }

    static func fechaFormateada(_ fecha: Date) -> String {
        FormatoNumeros.fechaAbreviada(fecha)
    }
}

/// Panel «Índice de búsqueda» de la sección Semántica: frescura, cobertura,
/// disponibilidad de los modelos de embeddings y el botón
/// de ponerlo al día. Los estados se leen con texto, nunca solo con color.
struct EstadoIndiceSemanticoVista: View {
    let indice: EstadoIndiceSemantico

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("indice.titulo"),
                   detalle: PresentacionIndiceSemantico.frescura(indice.estado)) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                switch indice.fase {
                case .inicial, .cargando:
                    Text(TextosZona02c.t("indice.leyendo"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                case let .error(mensaje):
                    Text(mensaje)
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(TextosZona02c.t("comun.reintentar")) { Task { await indice.cargar() } }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02c.t("indice.releer-accesible"))
                case .listo:
                    filas
                }
                if indice.reindexando {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.enCurso)
                            .foregroundStyle(Estilo.acento)
                            .accessibilityHidden(true)
                        Text(TextosZona02c.t("indice.actualizando"))
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                    }
                }
                if let mensaje = indice.mensaje {
                    Text(mensaje)
                        .font(Estilo.ayuda)
                        .foregroundStyle(indice.mensajeEsError ? Estilo.estadoError : Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(TextosZona02c.t(reintentar ? "comun.reintentar" : "indice.reindexar")) { Task { await indice.reindexar() } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(indice.reindexando || indice.fase == .cargando)
                        .accessibilityLabel(TextosZona02c.t("indice.reindexar-accesible"))
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var reintentar: Bool { PresentacionIndiceSemantico.problemas(indice.estado).reintentable }

    @ViewBuilder
    private var filas: some View {
        Text(PresentacionIndiceSemantico.cobertura(indice.estado))
            .font(Estilo.ayuda)
            .foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
        ForEach(PresentacionIndiceSemantico.problemas(indice.estado).frases, id: \.self) { frase in
            Label { Text(verbatim: frase) } icon: { IconoPixel(.aviso).accessibilityHidden(true) }
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text(PresentacionIndiceSemantico.conQueBusca(indice.estado))
            .font(Estilo.ayuda)
            .foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
    }
}
