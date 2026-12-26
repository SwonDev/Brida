import GestorModelosCore
import Observation
import SwiftUI

enum FasePresentadaGrafo: Equatable {
    case sinConsultar, cargando, error, consultado

    static func resolver(cargando: Bool, tieneError: Bool, consultado: Bool) -> Self {
        if cargando { return .cargando }
        if tieneError { return .error }
        if consultado { return .consultado }
        return .sinConsultar
    }

    func etiqueta(locale: Locale = IdiomaApp.localeActiva) -> String {
        switch self {
        case .sinConsultar: TextosZona02a.t("ficha.grafo.sin-consultar", locale: locale)
        case .cargando: TextosZona02a.t("ficha.grafo.cargando", locale: locale)
        case .error: TextosZona02a.t("ficha.grafo.error", locale: locale)
        case .consultado: TextosZona02a.t("ficha.grafo.consultado", locale: locale)
        }
    }
}

enum PresentacionGrafoFicha {
    struct ErrorVisible: Equatable {
        let mensaje: String
        let accion: String
    }

    /// La causa queda para el estado interno; la vista siempre ofrece una explicación legible.
    static func errorVisible(
        _ causaInterna: String,
        cargarMas: Bool = false,
        locale: Locale = IdiomaApp.localeActiva
    ) -> ErrorVisible {
        _ = causaInterna
        let claveMensaje = cargarMas ? "ficha.grafo.error-mas" : "ficha.grafo.error-lectura"
        return ErrorVisible(
            mensaje: TextosZona02a.t(claveMensaje, locale: locale),
            accion: TextosZona02a.t("ficha.grafo.reintentar", locale: locale)
        )
    }

    static func etiquetaNodo(_ etiqueta: String?, id: String, reserva: String) -> String {
        guard let etiqueta = etiqueta?.trimmingCharacters(in: .whitespacesAndNewlines),
              !etiqueta.isEmpty, etiqueta.caseInsensitiveCompare(id) != .orderedSame else { return reserva }
        return etiqueta
    }

    static func direccion(_ valor: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        switch valor.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "entrante": TextosZona02a.t("ficha.grafo.direccion-entrante", locale: locale)
        case "saliente": TextosZona02a.t("ficha.grafo.direccion-saliente", locale: locale)
        default: TextosZona02a.t("ficha.grafo.direccion-desconocida", locale: locale)
        }
    }

    static func estado(_ valor: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        switch valor.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "verificado": TextosZona02a.t("ficha.grafo.relacion-verificada", locale: locale)
        case "no_verificado", "no_verificada": TextosZona02a.t("ficha.grafo.relacion-no-verificada", locale: locale)
        default: TextosZona02a.t("ficha.grafo.estado-desconocido", locale: locale)
        }
    }
}

extension IdFichaUniversal {
    var idGrafo: String? {
        switch tipo {
        case .grafo: return referencia
        case .modelo:
            if let repo = IdentidadModeloRecomendados.repo(deId: referencia) { return "modelo:\(repo)" }
            return referencia.hasPrefix("civitai:") ? "modelo:\(referencia)" : nil
        case .motor: return "motor:\(referencia)"
        case .generacion, .receta: return "generacion:\(referencia)"
        default: return nil
        }
    }
}

@Observable
@MainActor
final class EstadoGrafoFicha {
    private let cliente: BackendCliente
    private(set) var grafos: [String: RespuestaGrafoConsulta] = [:]
    private(set) var relacionesGrafo: [String: [RelacionGrafoConsulta]] = [:]
    private(set) var siguientesCursores: [String: Int] = [:]
    private(set) var erroresGrafo: [String: String] = [:]
    private(set) var erroresMasGrafo: [String: String] = [:]
    private(set) var cargandoGrafo: Set<String> = []
    /// Se pidió releer mientras se leía: lo que está llegando puede ser de antes del cambio.
    private var porReleer: Set<String> = []
    /// Entidades que Brida no conoce: no es un fallo de lectura.
    private(set) var desconocidas: Set<String> = []

    init(cliente: BackendCliente = BackendCliente()) { self.cliente = cliente }

    func cargar(_ id: String) async {
        guard grafos[id] == nil, erroresGrafo[id] == nil else { return }
        await leer(id)
    }

    /// Vuelve a leerlo al abrir la ficha o tras un cambio; mientras tanto, y si falla, sigue a la vista lo que había.
    func refrescar(_ id: String) async {
        if cargandoGrafo.contains(id) {
            porReleer.insert(id)
        } else if grafos[id] == nil {
            await reintentar(id)
        } else {
            await leer(id)
        }
    }

    /// Lee la primera página y las que falten: los recuentos del mapa cuentan todo.
    private func leer(_ id: String) async {
        guard cargandoGrafo.insert(id).inserted else { return }
        await leerPrimera(id)
        while siguientesCursores[id] != nil, erroresMasGrafo[id] == nil, !porReleer.contains(id), !Task.isCancelled {
            await leerSiguiente(id)
        }
        terminarLectura(id)
    }

    /// Suelta la lectura y hace la que se pidió mientras tanto. En su propia tarea: la que termina puede estar
    /// cancelada porque se cerró la vista que la empezó.
    private func terminarLectura(_ id: String) {
        cargandoGrafo.remove(id)
        if porReleer.remove(id) != nil { Task { await leer(id) } }
    }

    private func leerPrimera(_ id: String) async {
        do {
            let respuesta = try await cliente.consultarGrafo(id)
            grafos[id] = respuesta
            relacionesGrafo[id] = respuesta.relaciones ?? []
            siguientesCursores[id] = respuesta.siguienteCursor
            erroresGrafo[id] = nil
            erroresMasGrafo[id] = nil
            desconocidas.remove(id)
        } catch where grafos[id] == nil {
            erroresGrafo[id] = ErrorLegible.causaEnFrase(error)
            if case ErrorBackend.fallo(codigo: "no_encontrado", _) = error { desconocidas.insert(id) }
        } catch {}
    }

    func cargarMas(_ id: String) async {
        guard siguientesCursores[id] != nil, cargandoGrafo.insert(id).inserted else { return }
        await leerSiguiente(id)
        terminarLectura(id)
    }

    private func leerSiguiente(_ id: String) async {
        guard let cursor = siguientesCursores[id] else { return }
        do {
            let pagina = try await cliente.consultarGrafo(id, cursor: cursor)
            let anteriores = relacionesGrafo[id] ?? []
            var idsVistos = Set(anteriores.map(\.id))
            let nuevas = (pagina.relaciones ?? []).filter { idsVistos.insert($0.id).inserted }
            relacionesGrafo[id] = anteriores + nuevas
            siguientesCursores[id] = pagina.siguienteCursor
            erroresMasGrafo[id] = nil
        } catch {
            erroresMasGrafo[id] = ErrorLegible.causaEnFrase(error)
        }
    }

    func reintentar(_ id: String) async {
        guard !cargandoGrafo.contains(id) else { return }
        grafos[id] = nil
        relacionesGrafo[id] = nil
        siguientesCursores[id] = nil
        erroresGrafo[id] = nil
        erroresMasGrafo[id] = nil
        desconocidas.remove(id)
        await cargar(id)
    }

    func faseVisible(_ id: String) -> FasePresentadaGrafo {
        FasePresentadaGrafo.resolver(cargando: cargandoGrafo.contains(id),
                                     tieneError: !desconocidas.contains(id) && (erroresGrafo[id] != nil || erroresMasGrafo[id] != nil),
                                     consultado: grafos[id] != nil)
    }
}

struct RelacionesGrafoFicha: View {
    let id: String
    let origen: IdFichaUniversal
    let estado: EstadoGrafoFicha
    /// En una ficha que ya enseña sus relaciones por otra vía, solo lo que Brida sabe por haberlo usado.
    var soloHechos = false
    /// La ficha del modelo ya enseña lo que Brida ajustó por el uso, con su botón de deshacer.
    var conAprendidoDelUso = true
    /// La ficha del modelo tiene una tarjeta con todas sus medidas.
    var conMedidas = true
    /// Lo que la ficha del modelo puede hacer ahí mismo.
    var acciones = AccionesMapa()
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if soloHechos, estado.desconocidas.contains(id) {
                EmptyView()
            } else if estado.desconocidas.contains(id) {
                Text(TextosZona02a.t("ficha.grafo.desconocida")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else if estado.cargandoGrafo.contains(id), estado.grafos[id] == nil {
                Text(TextosZona02a.t("ficha.grafo.cargando-relaciones")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else if let error = estado.erroresGrafo[id] {
                let presentacion = PresentacionGrafoFicha.errorVisible(error)
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(presentacion.mensaje).font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(presentacion.accion) { Task { await estado.reintentar(id) } }
                        .buttonStyle(.bridaSecundario)
                }
            } else if estado.grafos[id] != nil, (estado.relacionesGrafo[id] ?? []).isEmpty {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(TextosZona02a.t("ficha.grafo.sin-relaciones")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    if estado.siguientesCursores[id] != nil { controlCargaMas }
                    else {
                        Button(TextosZona02a.t("ficha.grafo.consultar")) { Task { await estado.reintentar(id) } }
                            .buttonStyle(.bridaSecundario)
                    }
                }
            } else if estado.grafos[id] != nil {
                let relaciones = (estado.relacionesGrafo[id] ?? [])
                    .filter { conAprendidoDelUso || !PresentacionHechosModelo.esAprendidoDelUso($0) }
                    .filter { conMedidas || PresentacionHechosModelo.grupo($0) != .medidas }
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    MapaModeloVista(relaciones: relaciones, origen: origen, titulo: origen.titulo ?? origen.tipo.titulo,
                                    acciones: acciones)
                    controlCargaMas
                    let resto = relaciones.filter { PresentacionHechosModelo.grupo($0) == nil }
                    if !soloHechos, !resto.isEmpty {
                        DesplegableBrida(TextosZona02a.t("ficha.grafo.relaciones")) {
                            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                                ForEach(resto) { fila($0) }
                            }
                            .padding(.top, Estilo.espacioControl)
                        }
                    }
                }
            } else {
                Button(TextosZona02a.t("ficha.grafo.consultar")) { Task { await estado.cargar(id) } }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityValue(estado.faseVisible(id).etiqueta())
    }

    private func fila(_ relacion: RelacionGrafoConsulta) -> some View {
        let reserva = TextosZona02a.t("ficha.grafo.entidad")
        let sinDato = relacion.estado == "desconocido"
        let etiquetaVisible = sinDato ? TextosZona02a.t("comun.sin-dato")
            : PresentacionGrafoFicha.etiquetaNodo(relacion.nodo.etiqueta, id: relacion.nodo.id, reserva: reserva)
        let destino = IdFichaUniversal(tipo: .grafo, referencia: relacion.nodo.id, titulo: etiquetaVisible)
        return Button {
            secciones?.solicitarFicha(destino, desde: origen)
            openWindow(id: VentanaFichaUniversalScene.id, value: destino)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(etiquetaVisible).font(Estilo.cuerpo).lineLimit(1).truncationMode(.middle)
                HStack(spacing: Estilo.espacioMicro) {
                    Text(PresentacionGrafoFicha.direccion(relacion.sentido))
                    Text(etiqueta(relacion.tipo))
                    Text(PresentacionGrafoFicha.estado(relacion.estado))
                }
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bridaSecundario)
        .disabled(sinDato || !destino.valido)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var controlCargaMas: some View {
        if let error = estado.erroresMasGrafo[id] {
            let presentacion = PresentacionGrafoFicha.errorVisible(error, cargarMas: true)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(presentacion.mensaje).font(Estilo.ayuda)
                    .foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                Button(presentacion.accion) { Task { await estado.cargarMas(id) } }
                    .buttonStyle(.bridaSecundario)
            }
        } else if estado.cargandoGrafo.contains(id) {
            Text(TextosZona02a.t("ficha.grafo.cargando-relaciones")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        } else if estado.siguientesCursores[id] != nil {
            Button(TextosZona02a.t("ficha.grafo.cargar-mas")) { Task { await estado.cargarMas(id) } }
                .buttonStyle(.bridaSecundario)
        }
    }

    private func etiqueta(_ tipo: String) -> String {
        switch tipo {
        case "variante": TextosZona02a.t("ficha.grafo.tipo-variante")
        case "archivo": TextosZona02a.t("ficha.grafo.tipo-archivo")
        case "almacenamiento": TextosZona02a.t("ficha.grafo.tipo-almacenamiento")
        case "revision": TextosZona02a.t("ficha.grafo.tipo-revision")
        case "motor_compatible": TextosZona02a.t("ficha.grafo.tipo-motor-compatible")
        case "configuracion": TextosZona02a.t("ficha.grafo.tipo-configuracion")
        case "extra": TextosZona02a.t("ficha.grafo.tipo-componente")
        case "harness": TextosZona02a.t("ficha.grafo.tipo-entorno-de-uso")
        case "generacion": TextosZona02a.t("ficha.grafo.tipo-generacion")
        case "medida": TextosZona02a.t("ficha.hechos.medidas")
        case "ajuste": TextosZona02a.t("ficha.hechos.ajustes")
        case "mejora": TextosZona02a.t("ficha.hechos.mejoras")
        case "hallazgo": TextosZona02a.t("ficha.hechos.hallazgos")
        case "incidencia", "reparacion": TextosZona02a.t("ficha.hechos.historial")
        default: TextosZona02a.t("ficha.grafo.tipo-relacion")
        }
    }

}
