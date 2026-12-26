//
//  VistaMotores+ControlServidores.swift: arrancar, parar y reiniciar servidores de motor
//
//  Una fila por instancia del gestor. Cada acción se prepara en el backend y se confirma con la huella
//  que se preparó. Parar o reiniciar con peticiones en curso pide confirmación con su número; arrancar
//  nunca corta nada y no pide confirmación. El nombre visible y el estado los decide el backend.
//

import GestorModelosCore
import Observation
import SwiftUI

/// Regla pura: qué acciones necesitan confirmación antes de ejecutarse.
enum ReglaControlServidorMotor {
    /// Arrancar no corta nada. Parar o reiniciar con peticiones en curso sí.
    static func requiereConfirmacion(accion: AccionServidorMotor, enVuelo: Int) -> Bool {
        accion != .arrancar && enVuelo > 0
    }

    static func titulo(_ accion: AccionServidorMotor) -> String {
        switch accion {
        case .arrancar: TextosZona02d.t("harness.arrancar")
        case .parar: TextosZona02d.t("inventario.parar")
        case .reiniciar: TextosZona02d.t("estudio.video.reiniciar")
        }
    }

    /// «1 petición» / «2 peticiones»: el número se lee como se dice.
    static func peticiones(_ cantidad: Int) -> String {
        TextosZona02d.cantidad(cantidad, uno: "inicio.peticion-uno", varios: "inicio.peticion-otros")
    }

    /// Mensaje para cada código de error del backend; el del backend se muestra si no hay uno propio.
    static func aviso(_ error: ErrorServidorMotor) -> String {
        switch error.codigo {
        case "huella": TextosZona02d.t("motores.servidores.error-huella")
        case "en_vuelo": TextosZona02d.t("motores.servidores.error-en-vuelo")
        case "parada": TextosZona02d.t("motores.servidores.error-parada")
        case "arranque": TextosZona02d.t("motores.servidores.error-arranque")
        case "contrato": TextosZona02d.t("motores.servidores.error-contrato")
        case "puerto": TextosZona02d.t("motores.servidores.error-puerto")
        default: ErrorLegible.legible(error.mensaje)
        }
    }
}

enum FaseControlServidores: Equatable {
    case inicial, cargando, listo
    case error(String)
}

/// Acción preparada que espera confirmación porque cortaría peticiones en curso.
struct ConfirmacionServidorMotor: Equatable {
    let accion: AccionServidorMotor
    let instancia: String
    let nombre: String
    let enVuelo: Int
    let huella: String
}

struct AccionServidorMotorEnCurso: Equatable {
    let instancia: String
    let accion: AccionServidorMotor
}

@Observable
@MainActor
final class AlmacenControlServidores {
    private let cliente: any ClienteServidoresMotor
    private let vigilante: (any ClienteAjustesMotor)?
    private(set) var fase: FaseControlServidores = .inicial
    private(set) var instancias: [InstanciaServidorMotor] = []
    private(set) var enCurso: AccionServidorMotorEnCurso?
    private(set) var aviso: String?
    private(set) var avisoEsError = false
    private(set) var pendiente: ConfirmacionServidorMotor?

    init(cliente: any ClienteServidoresMotor = BackendCliente(),
         vigilante: (any ClienteAjustesMotor)? = nil) {
        self.cliente = cliente
        self.vigilante = vigilante
    }

    /// Una pasada del vigilante al abrir Motores: deja en marcha lo que el autoarranque declara.
    /// Si falla, el panel lo dice; no se descarta el error.
    func vigilarAlAbrir() async {
        guard let vigilante else { return }
        do {
            let respuesta = try await vigilante.vigilarServidoresMotor()
            if let error = respuesta.error { mostrarError(error) }
        } catch {
            mostrarTexto(Self.texto(error))
        }
    }

    func cargar() async {
        if instancias.isEmpty { fase = .cargando }
        do {
            let respuesta = try await cliente.estadoServidoresMotor()
            if let error = respuesta.error {
                fase = .error(ErrorLegible.legible(error.mensaje))
                return
            }
            instancias = respuesta.instancias ?? []
            fase = .listo
        } catch {
            fase = .error(Self.texto(error))
        }
    }

    /// Un clic: si la acción puede cortar peticiones, deja la confirmación pendiente; si no, la ejecuta.
    func pedir(_ accion: AccionServidorMotor, instancia: InstanciaServidorMotor) async {
        guard enCurso == nil, pendiente == nil else { return }
        enCurso = AccionServidorMotorEnCurso(instancia: instancia.instancia, accion: accion)
        aviso = nil
        defer { enCurso = nil }
        do {
            let respuesta = try await cliente.prepararServidorMotor(accion: accion,
                                                                    instancia: instancia.instancia)
            guard let preparacion = respuesta.preparacion else {
                if let error = respuesta.error {
                    mostrarError(error)
                } else {
                    mostrarTexto(TextosZona02d.t("motores.servidores.error-preparar"))
                }
                return
            }
            if ReglaControlServidorMotor.requiereConfirmacion(accion: accion, enVuelo: preparacion.enVuelo) {
                pendiente = ConfirmacionServidorMotor(accion: accion, instancia: instancia.instancia,
                                                      nombre: preparacion.nombre,
                                                      enVuelo: preparacion.enVuelo, huella: preparacion.huella)
                return
            }
            await confirmar(accion, instancia: instancia.instancia, nombre: preparacion.nombre,
                            huella: preparacion.huella, forzar: false)
        } catch {
            mostrarTexto(Self.texto(error))
        }
    }

    /// La persona acepta cortar las peticiones. Se retira la pendiente de forma síncrona para que al
    /// cerrarse el diálogo no la borre antes de ejecutar.
    func aceptarPendiente() -> ConfirmacionServidorMotor? {
        guard let pendiente else { return nil }
        self.pendiente = nil
        return pendiente
    }

    func ejecutarAceptada(_ aceptada: ConfirmacionServidorMotor) async {
        enCurso = AccionServidorMotorEnCurso(instancia: aceptada.instancia, accion: aceptada.accion)
        defer { enCurso = nil }
        await confirmar(aceptada.accion, instancia: aceptada.instancia, nombre: aceptada.nombre,
                        huella: aceptada.huella, forzar: true)
    }

    func cancelarPendiente() {
        pendiente = nil
    }

    private func confirmar(_ accion: AccionServidorMotor, instancia: String, nombre: String,
                           huella: String, forzar: Bool) async {
        do {
            let entrada = EntradaConfirmarServidorMotor(accion: accion, instancia: instancia,
                                                        huella: huella, forzar: forzar)
            let respuesta = try await cliente.confirmarServidorMotor(entrada)
            if let error = respuesta.error {
                mostrarError(error)
            } else if respuesta.resultado?.cambio == false {
                // No es un fallo: ya estaba así y no se tocó nada.
                aviso = TextosZona02d.t(accion == .parar ? "motores.servidores.ya-estaba-parado" : "motores.servidores.ya-estaba-en-marcha",
                                        nombre)
                avisoEsError = false
            } else {
                aviso = TextosZona02d.t("motores.servidores.hecho", "\(ReglaControlServidorMotor.titulo(accion))", "\(nombre)")
                avisoEsError = false
            }
            await cargar()
        } catch {
            mostrarTexto(Self.texto(error))
        }
    }

    private func mostrarError(_ error: ErrorServidorMotor) {
        aviso = ReglaControlServidorMotor.aviso(error)
        avisoEsError = true
    }

    private func mostrarTexto(_ texto: String) {
        aviso = texto
        avisoEsError = true
    }

    /// Errores del runner con su causa real, no un texto genérico: el panel dice qué pasó y qué hacer.
    static func texto(_ error: Error) -> String {
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado:
                return TextosZona02d.t("motores.servidores.error-tardanza")
            case .stdinNoEsJSON, .stdinNoPermitido, .stdinExcesivo:
                return TextosZona02d.t("motores.servidores.error-envio")
            case .codigoSalida, .contratoInvalido, .falloContrato:
                return TextosZona02d.t("motores.servidores.error-servicio")
            case .procesoNoDisponible:
                return TextosZona02d.t("motores.servidores.error-no-encontrado")
            default:
                break
            }
        }
        return ErrorLegible.causa(error, respaldo: TextosZona02d.t("comun.no-se-pudo-completar-accion"))
    }
}

struct PanelControlServidoresMotor: View {
    @State private var almacen = AlmacenControlServidores(vigilante: BackendCliente())
    @State private var fichaAbierta: InstanciaServidorMotor?

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("motores.servidores.titulo"),
                   detalle: TextosZona02d.t("motores.servidores.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                contenido
                if let aviso = almacen.aviso {
                    Text(aviso)
                        .font(Estilo.ayuda)
                        .foregroundStyle(almacen.avisoEsError ? Estilo.estadoError : Estilo.textoSecundario)
                        .accessibilityIdentifier("control-servidores-aviso")
                }
            }
        }
        .task {
            // Una pasada al abrir: deja en marcha lo que el autoarranque declara (el servicio de
            // inicio del Mac o su visor).
            await almacen.vigilarAlAbrir()
            await almacen.cargar()
            // Capturas: abre la ficha pedida sin simular un clic (--ficha-motor=simulado).
            if ArgumentosCaptura.esCaptura,
               let objetivo = ArgumentosCaptura.valor("ficha-motor"),
               let instancia = almacen.instancias.first(where: { $0.instancia == objetivo }) {
                fichaAbierta = instancia
            }
        }
        .hojaBrida(item: $fichaAbierta, titulo: TextosZona02d.t("motores.servidores.ficha-titulo")) { instancia in
            FichaServidorMotorVista(instancia: instancia.instancia)
        }
        .onChange(of: fichaAbierta?.instancia) { _, _ in
            Task { await almacen.cargar() }
        }
        .dialogoBrida(
            tituloConfirmacion,
            isPresented: Binding(
                get: { almacen.pendiente != nil },
                set: { if !$0 { almacen.cancelarPendiente() } }),
            mensaje: TextosZona02d.t("motores.servidores.confirmar-mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("motores.servidores.confirmar-cortar", "\(verboConfirmacion)"), destructiva: true) {
                guard let aceptada = almacen.aceptarPendiente() else { return }
                Task { await almacen.ejecutarAceptada(aceptada) }
            }
        )
    }

    private var tituloConfirmacion: String {
        guard let pendiente = almacen.pendiente else { return "" }
        return TextosZona02d.t("motores.servidores.confirmar-titulo",
                               ReglaControlServidorMotor.titulo(pendiente.accion),
                               pendiente.nombre,
                               ReglaControlServidorMotor.peticiones(pendiente.enVuelo))
    }

    private var verboConfirmacion: String {
        almacen.pendiente?.accion == .reiniciar ? TextosZona02d.t("motores.servidores.verbo-reiniciar") : TextosZona02d.t("motores.servidores.verbo-parar")
    }

    @ViewBuilder
    private var contenido: some View {
        switch almacen.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02d.t("motores.servidores.cargando-seccion"), forma: .lineas)
        case let .error(causa):
            EstadoSinDatos(titulo: TextosZona02d.t("motores.servidores.error"),
                           causa: causa, esError: true, accion: TextosZona02d.t("comun.reintentar")) {
                Task { await almacen.cargar() }
            }
        case .listo:
            if almacen.instancias.isEmpty {
                EstadoSinDatos(titulo: TextosZona02d.t("motores.servidores.vacio-titulo"),
                               causa: TextosZona02d.t("motores.servidores.vacio-causa"),
                               esError: false) {
                    Task { await almacen.cargar() }
                }
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    ForEach(almacen.instancias) { instancia in
                        fila(instancia)
                    }
                }
            }
        }
    }

    private func fila(_ instancia: InstanciaServidorMotor) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(instancia.nombre)
                    .font(Estilo.fuente(.valor))
                    .foregroundStyle(Estilo.texto)
                Text(descripcion(instancia))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            botones(instancia)
        }
        .accessibilityElement(children: .contain)
    }

    private func descripcion(_ instancia: InstanciaServidorMotor) -> String {
        guard instancia.activa else { return TextosZona02d.t("voz.tiempo-real.parado") }
        let motor = NombreModelo.motorPresentable(instancia.motor) ?? TextosZona02d.t("comun.sin-dato")
        let version = instancia.version.map { TextosZona02d.t("motores.servidores.version-sufijo", "\($0)") } ?? ""
        let peticiones = instancia.enVuelo > 0
            ? TextosZona02d.t("motores.servidores.peticiones-sufijo", "\(ReglaControlServidorMotor.peticiones(instancia.enVuelo))") : ""
        return TextosZona02d.t("motores.servidores.en-marcha", "\(motor)", "\(version)", "\(peticiones)")
    }

    @ViewBuilder
    private func botones(_ instancia: InstanciaServidorMotor) -> some View {
        HStack(spacing: Estilo.espacioMicro) {
            if instancia.activa {
                accion(.parar, instancia)
                accion(.reiniciar, instancia)
            } else {
                accion(.arrancar, instancia)
            }
            Button(TextosZona02d.t("motores.servidores.ficha")) { fichaAbierta = instancia }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02d.t("motores.servidores.abrir-ficha", "\(instancia.nombre)"))
                .tooltipBrida(TextosZona02d.t("motores.servidores.ficha-tooltip"))
        }
    }

    /// Todas las filas comparten jerarquía: la acción de una fila no es «la principal de la zona», así
    /// que ninguna se pinta como primaria (serían varios botones primarios en el mismo panel).
    @ViewBuilder
    private func accion(_ accion: AccionServidorMotor, _ instancia: InstanciaServidorMotor) -> some View {
        let ocupada = almacen.enCurso == AccionServidorMotorEnCurso(instancia: instancia.instancia, accion: accion)
        Button {
            Task { await almacen.pedir(accion, instancia: instancia) }
        } label: {
            Text(ocupada ? TextosZona02d.t("motores.servidores.titulo-ocupada", "\(ReglaControlServidorMotor.titulo(accion))") : ReglaControlServidorMotor.titulo(accion))
        }
        .buttonStyle(.bridaSecundario)
        .disabled(almacen.enCurso != nil)
        .accessibilityLabel(TextosZona02d.t("comun.dos-partes", "\(ReglaControlServidorMotor.titulo(accion))", "\(instancia.nombre)"))
    }
}
