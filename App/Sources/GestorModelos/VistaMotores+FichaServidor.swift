//
//  VistaMotores+FichaServidor.swift: ficha de un motor con versiones, ajustes, autoarranque y
//  registro. Se abre desde cada fila de Motores › Servidores.
//
//  Los cuatro límites (contexto máximo, paralelismo, puerto y TTL) se guardan en el gestor y los
//  aplica el motor al arrancar. En los servidores reales el puerto lo fija su servicio y el reinicio
//  lo sostiene el servicio de inicio: la ficha lo dice y no ofrece un control sin efecto.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

// MARK: - Regla pura de validación (probada sin ventana)

enum ErrorAjustesMotor: Error, Equatable {
    case mensaje(String)

    var texto: String {
        switch self {
        case let .mensaje(texto): texto
        }
    }
}

enum ModoSMTPLX: String, CaseIterable, Identifiable {
    case off, standard, extreme

    var id: String { rawValue }
    var etiqueta: String {
        switch self {
        case .off: TextosZona02e.t("core.presentacion-inspector.desactivado")
        case .standard: TextosZona02e.t("app.vista-motores-ficha-servidor.estandar")
        case .extreme: TextosZona02e.t("app.vista-motores-ficha-servidor.extremo")
        }
    }
}

func modoSMTPLXAGuardar(motor: String?, seleccion: String, guardado: String) -> String {
    guard motor?.lowercased() == "mtplx" else {
        return ModoSMTPLX(rawValue: guardado) == nil ? "off" : guardado
    }
    return seleccion
}

enum EstadoFichaMTPLX: Equatable {
    case correcto, degradado, desconocido

    init(_ valor: String?) {
        switch valor {
        case .some("correcto"): self = .correcto
        case .some("degradado"): self = .degradado
        default: self = .desconocido
        }
    }

    var etiqueta: String {
        switch self {
        case .correcto: TextosZona02e.t("app.vista-motores-ficha-servidor.correcto")
        case .degradado: TextosZona02e.t("app.vista-motores-ficha-servidor.degradado")
        case .desconocido: TextosZona02e.t("core.presentacion-artefacto.sin-confirmar")
        }
    }
}

func motivoGeneralSaludVisible(_ salud: SaludMotorMTPLX) -> String? {
    guard let motivo = salud.motivo,
          !motivo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          salud.estado != "correcto" else { return nil }
    let causasEspecificas = [salud.motivoDrafterNoDisponible, salud.motivoVueltaAtras]
    guard !causasEspecificas.contains(where: {
        $0?.trimmingCharacters(in: .whitespacesAndNewlines) == motivo.trimmingCharacters(in: .whitespacesAndNewlines)
    }) else { return nil }
    return motivo
}

enum ReglaAjustesMotor {
    static func ajustes(contexto: String, paralelismo: String, puerto: String, ttl: String,
                        razonamiento: Bool = false, ssdOffload: Bool = false,
                        mtplxSMode: String = "off",
                        limites: LimitesAjustesMotor) -> Result<AjustesMotorServidor, ErrorAjustesMotor> {
        guard ModoSMTPLX(rawValue: mtplxSMode) != nil else {
            return .failure(.mensaje(TextosZona02e.t("app.vista-motores-ficha-servidor.s-mode-elige-desactivado-estandar-o")))
        }
        guard let contextoNumero = entero(contexto) else {
            return .failure(.mensaje(TextosZona02d.t("motores.ficha.error-contexto-entero")))
        }
        if contextoNumero != 0, !(limites.contextoMin...limites.contextoMax).contains(contextoNumero) {
            return .failure(.mensaje(TextosZona02d.t("motores.ficha.error-contexto-rango", "\(numero(limites.contextoMin))", "\(numero(limites.contextoMax))")))
        }
        guard let paralelo = entero(paralelismo),
              (limites.paralelismoMin...limites.paralelismoMax).contains(paralelo) else {
            return .failure(.mensaje(TextosZona02d.t("motores.ficha.error-paralelismo", "\(limites.paralelismoMin)", "\(limites.paralelismoMax)")))
        }
        guard let ttlNumero = entero(ttl),
              (limites.ttlMinS...limites.ttlMaxS).contains(ttlNumero) else {
            return .failure(.mensaje(TextosZona02d.t("motores.ficha.error-ttl", "\(limites.ttlMinS)", "\(numero(limites.ttlMaxS))")))
        }
        let puertoNumero: Int
        if limites.puertoEditable {
            guard let valor = entero(puerto),
                  (limites.puertoMin...limites.puertoMax).contains(valor) else {
                return .failure(.mensaje(TextosZona02d.t("motores.ficha.error-puerto", "\(limites.puertoMin)", "\(limites.puertoMax)")))
            }
            puertoNumero = valor
        } else {
            puertoNumero = limites.puertoMin
        }
        return .success(AjustesMotorServidor(contexto: contextoNumero, paralelismo: paralelo,
                                             puerto: puertoNumero, ttlS: ttlNumero,
                                             razonamientoProfundo: razonamiento, ssdOffload: ssdOffload,
                                             mtplxSMode: mtplxSMode))
    }

    /// Acepta lo que se ve: el campo puede mostrar 16.384 con el separador del idioma.
    private static func entero(_ texto: String) -> Int? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
        return Int(limpio)
    }

    private static func numero(_ valor: Int) -> String {
        FormatoNumeros.entero(valor)
    }
}

// MARK: - Almacén

enum FaseFichaServidor: Equatable { case inicial, cargando, listo, error(String) }

struct ConfirmacionConmutar: Equatable {
    let version: String
    let activa: Bool
    let enVuelo: Int
    let huella: String
}

@Observable
@MainActor
final class AlmacenFichaServidorMotor {
    private let cliente: any ClienteAjustesMotor
    let instancia: String
    private(set) var fase: FaseFichaServidor = .inicial
    private(set) var ficha: FichaServidorMotor?
    private(set) var aviso: String?
    private(set) var avisoEsError = false
    private(set) var trabajando = false
    private(set) var pendiente: ConfirmacionConmutar?
    private(set) var lineas: [LineaRegistro] = []
    private(set) var errorRegistro: String?
    private(set) var rutaRegistro: String?
    private var contadorLineas = 0

    init(instancia: String, cliente: any ClienteAjustesMotor = BackendCliente(),
         fichaInicial: FichaServidorMotor? = nil) {
        self.instancia = instancia
        self.cliente = cliente
        self.ficha = fichaInicial
        self.fase = fichaInicial == nil ? .inicial : .listo
    }

    var versiones: [VersionMotorServidor] { ficha?.versiones ?? [] }

    func cargar() async {
        if ficha == nil { fase = .cargando }
        do {
            let respuesta = try await cliente.fichaServidorMotor(instancia: instancia)
            if let error = respuesta.error {
                fase = .error(Self.mensaje(error))
                return
            }
            ficha = respuesta.ficha
            fase = respuesta.ficha == nil ? .error(TextosZona02d.t("motores.ficha.error-sin-ficha")) : .listo
        } catch {
            fase = .error(Self.texto(error))
        }
    }

    /// Guarda los topes y, si se indican, el autoarranque. Devuelve si el backend lo aceptó.
    func guardar(contexto: String, paralelismo: String, puerto: String, ttl: String,
                 razonamiento: Bool = false, ssdOffload: Bool = false,
                 mtplxSMode: String = "off",
                 auto: AutoEntradaMotor?) async -> Bool {
        guard !trabajando, let ficha else { return false }
        switch ReglaAjustesMotor.ajustes(contexto: contexto, paralelismo: paralelismo,
                                         puerto: puerto, ttl: ttl,
                                         razonamiento: razonamiento, ssdOffload: ssdOffload,
                                         mtplxSMode: mtplxSMode,
                                         limites: ficha.limites) {
        case let .failure(error):
            aviso = error.texto
            avisoEsError = true
            return false
        case let .success(ajustes):
            trabajando = true
            defer { trabajando = false }
            do {
                let respuesta = try await cliente.guardarAjustesMotor(
                    EntradaGuardarAjustesMotor(instancia: instancia, ajustes: ajustes, auto: auto))
                if let error = respuesta.error {
                    aviso = Self.mensaje(error)
                    avisoEsError = true
                    return false
                }
                if let nueva = respuesta.ficha { self.ficha = nueva }
                aviso = respuesta.aviso ?? TextosZona02d.t("motores.ficha.ajustes-guardados")
                avisoEsError = false
                return true
            } catch {
                aviso = Self.texto(error)
                avisoEsError = true
                return false
            }
        }
    }

    /// Aplica el autoarranque ahora (arranca o para y da de baja el servicio de inicio).
    func aplicarAuto(arranque: Bool, reinicio: Bool?) async -> Bool {
        guard !trabajando else { return false }
        trabajando = true
        defer { trabajando = false }
        do {
            let respuesta = try await cliente.guardarAutoMotor(
                EntradaAutoMotor(instancia: instancia,
                                 auto: AutoEntradaMotor(arranque: arranque, reinicio: reinicio),
                                 aplicar: true))
            if let error = respuesta.error {
                aviso = Self.mensaje(error)
                avisoEsError = true
                return false
            }
            if let nueva = respuesta.ficha { ficha = nueva }
            aviso = arranque ? TextosZona02d.t("motores.ficha.auto-activado")
                             : TextosZona02d.t("motores.ficha.auto-desactivado")
            avisoEsError = false
            return true
        } catch {
            aviso = Self.texto(error)
            avisoEsError = true
            return false
        }
    }

    /// Primer paso de la conmutación: prepara y, si hay peticiones, deja la confirmación pendiente.
    func pedirConmutar(_ version: String) async {
        guard !trabajando else { return }
        trabajando = true
        defer { trabajando = false }
        do {
            let respuesta = try await cliente.prepararConmutarVersion(instancia: instancia, version: version)
            if let error = respuesta.error {
                aviso = Self.mensaje(error)
                avisoEsError = true
                return
            }
            guard let preparacion = respuesta.preparacion else {
                aviso = TextosZona02d.t("motores.ficha.error-preparar-conmutacion")
                avisoEsError = true
                return
            }
            if preparacion.activa && preparacion.enVuelo > 0 {
                pendiente = ConfirmacionConmutar(version: version, activa: true,
                                                 enVuelo: preparacion.enVuelo, huella: preparacion.huella)
                return
            }
            await confirmar(version: version, huella: preparacion.huella, forzar: false)
        } catch {
            aviso = Self.texto(error)
            avisoEsError = true
        }
    }

    func aceptarPendiente() -> ConfirmacionConmutar? {
        guard let pendiente else { return nil }
        self.pendiente = nil
        return pendiente
    }

    func ejecutarAceptada(_ confirmacion: ConfirmacionConmutar) async {
        guard !trabajando else {
            aviso = TextosZona02d.t("comun.no-se-pudo-completar-accion")
            avisoEsError = true
            return
        }
        trabajando = true
        defer { trabajando = false }
        await confirmar(version: confirmacion.version, huella: confirmacion.huella, forzar: true)
    }

    func cancelarPendiente() { pendiente = nil }

    private func confirmar(version: String, huella: String, forzar: Bool) async {
        do {
            let respuesta = try await cliente.confirmarConmutarVersion(
                EntradaConmutarVersion(instancia: instancia, destino: version, huella: huella, forzar: forzar))
            if let error = respuesta.error {
                aviso = Self.mensaje(error)
                avisoEsError = true
            } else if respuesta.resultado?.cambio == false {
                aviso = TextosZona02d.t("motores.ficha.version-ya-activa")
                avisoEsError = false
            } else {
                let reiniciado = respuesta.resultado?.reiniciado == true
                aviso = TextosZona02d.t(reiniciado ? "motores.ficha.version-activa-reiniciada" : "motores.ficha.version-activa",
                                        version)
                avisoEsError = false
            }
            await cargar()
            await cargarRegistro()
        } catch {
            aviso = Self.texto(error)
            avisoEsError = true
        }
    }

    /// Una pasada del vigilante: deja en marcha lo que debe estarlo y refresca la ficha.
    func vigilar() async {
        guard !trabajando else { return }
        trabajando = true
        defer { trabajando = false }
        do {
            let respuesta = try await cliente.vigilarServidoresMotor()
            if let error = respuesta.error {
                aviso = Self.mensaje(error)
                avisoEsError = true
                return
            }
            let propia = respuesta.instancias?.first { $0.instancia == instancia }
            if let propia, propia.reiniciado {
                aviso = TextosZona02d.t("motores.ficha.motor-relanzado")
                avisoEsError = false
            } else if let motivo = propia?.motivo {
                aviso = TextosZona02d.t("motores.ficha.error-relanzar", "\(ErrorLegible.legible(motivo))")
                avisoEsError = true
            } else {
                aviso = propia?.activa == true ? TextosZona02d.t("motores.ficha.estado-en-marcha") : TextosZona02d.t("motores.ficha.estado-parado")
                avisoEsError = false
            }
            await cargar()
        } catch {
            aviso = Self.texto(error)
            avisoEsError = true
        }
    }

    func cargarRegistro() async {
        do {
            let respuesta = try await cliente.logsServidorMotor(instancia: instancia, lineas: 120)
            rutaRegistro = respuesta.ruta
            incorporar(respuesta.lineas)
            errorRegistro = nil
        } catch {
            errorRegistro = Self.texto(error)
        }
    }

    /// La cola crece: se conservan las líneas ya vistas y solo se añaden las nuevas.
    private func incorporar(_ nuevas: [String]) {
        var solape = min(lineas.count, nuevas.count)
        while solape > 0 {
            if Array(lineas.suffix(solape)).map(\.texto) == Array(nuevas.prefix(solape)) { break }
            solape -= 1
        }
        for texto in nuevas.dropFirst(solape) {
            contadorLineas += 1
            lineas.append(LineaRegistro(id: "\(contadorLineas)", texto: texto))
        }
        if lineas.count > 400 { lineas.removeFirst(lineas.count - 400) }
    }

    static func mensaje(_ error: ErrorServidorMotor) -> String {
        switch error.codigo {
        case "ajustes", "auto": return ErrorLegible.legible(error.mensaje)
        case "huella": return TextosZona02d.t("motores.servidores.error-huella")
        case "en_vuelo": return TextosZona02d.t("motores.servidores.error-en-vuelo")
        case "parada": return TextosZona02d.t("motores.ficha.error-parada")
        case "arranque": return ErrorLegible.legible(error.mensaje)
        case "version": return TextosZona02d.t("motores.ficha.error-version-no-instalada")
        case "contrato": return TextosZona02d.t("motores.servidores.error-contrato")
        case "instancia": return TextosZona02d.t("motores.ficha.error-motor-no-disponible")
        default: return ErrorLegible.legible(error.mensaje)
        }
    }

    static func texto(_ error: Error) -> String {
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02d.t("motores.ficha.error-tardanza")
            case .stdinNoEsJSON, .stdinNoPermitido, .stdinExcesivo:
                return TextosZona02d.t("motores.ficha.error-envio")
            default: break
            }
        }
        return ErrorLegible.causa(error, respaldo: TextosZona02d.t("comun.no-se-pudo-completar-accion"))
    }
}

// MARK: - Salud MTPLX

/// Panel aislado para que la ficha y sus capturas compartan la misma vista.
struct PanelSaludMTPLX: View {
    let salud: SaludMotorMTPLX?
    let ocupada: Bool
    let consultar: () -> Void

    private var estado: EstadoFichaMTPLX { EstadoFichaMTPLX(salud?.estado) }
    private var tono: InsigniaBrida.Tono {
        switch estado {
        case .correcto: .activo
        case .degradado: .error
        case .desconocido: .desconocido
        }
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02e.t("app.vista-motores-ficha-servidor.salud-mtplx"),
                   detalle: TextosZona02e.t("app.vista-motores-ficha-servidor.estado-publicado-por-health-datos-ausentes")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                InsigniaBrida(estado.etiqueta, tono: tono)
                    .accessibilityIdentifier("ficha-motor-mtplx-estado")
                if let salud {
                    Grid(alignment: .leading, horizontalSpacing: Estilo.espacioTarjeta,
                         verticalSpacing: Estilo.espacioControl) {
                        filaSalud(TextosZona02e.t("app.vista-motores-ficha-servidor.motor-nativo"), valor: salud.motorNativo.map { $0 ? TextosZona02e.t("core.resumen-modelo.activo") : TextosZona02e.t("app.vista-motores-ficha-servidor.inactivo") })
                        filaSalud(TextosZona02e.t("app.vista-motores-ficha-servidor.version-nativa"), valor: salud.versionMotorNativo)
                        filaSalud(TextosZona02e.t("app.vista-motores-ficha-servidor.cobertura-rondas"), valor: porcentajeSalud(salud.coberturaRondasPct))
                        filaSalud("Drafter", valor: salud.drafterActivo.map { $0 ? TextosZona02e.t("core.resumen-modelo.activo") : TextosZona02e.t("app.vista-motores-ficha-servidor.inactivo") })
                        filaSalud(TextosZona02e.t("app.vista-motores-ficha-servidor.modo-generacion"), valor: salud.modoGeneracion)
                    }
                    if let motivo = salud.motivoDrafterNoDisponible, !motivo.isEmpty {
                        textoMotivoSalud(TextosZona02e.t("app.vista-motores-ficha-servidor.drafter-no-disponible"), motivo)
                    }
                    if let motivo = salud.motivoVueltaAtras, !motivo.isEmpty {
                        textoMotivoSalud(TextosZona02e.t("app.vista-motores-ficha-servidor.vuelta-atras"), motivo)
                    }
                    if let motivo = motivoGeneralSaludVisible(salud) {
                        textoMotivoSalud(TextosZona02e.t("app.vista-motores-ficha-servidor.motivo"), motivo)
                    }
                } else {
                    Text(TextosBrida.texto("motores.mtplx.salud.ausente",
                                           respaldo: "MTPLX no publicó /health. Vuelve a leer la ficha para consultar el estado."))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoDesconocido)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ficha-motor-mtplx-salud-ausente")
                }
                Button(TextosBrida.texto("motores.mtplx.salud.consultar", respaldo: "Volver a consultar"), action: consultar)
                    .buttonStyle(.bridaSecundario)
                    .disabled(ocupada)
                    .accessibilityIdentifier("ficha-motor-mtplx-refrescar")
            }
        }
    }

    private func filaSalud(_ etiqueta: String, valor: String?) -> some View {
        let valorVisible = valor.flatMap { $0.isEmpty ? nil : $0 } ?? TextosZona02e.t("barra.memoria.presion.sin-dato")
        return GridRow {
            Text(etiqueta).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            Text(valorVisible)
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                .accessibilityLabel("\(etiqueta): \(valorVisible)")
        }
    }

    private func textoMotivoSalud(_ etiqueta: String, _ motivo: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(etiqueta)
            Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoDesconocido)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ficha-motor-mtplx-motivo-\(etiqueta.lowercased().replacingOccurrences(of: " ", with: "-"))")
        }
    }

    private func porcentajeSalud(_ valor: Double?) -> String? {
        guard let valor, valor.isFinite, (0...100).contains(valor) else { return nil }
        return FormatoNumeros.porCiento(FormatoNumeros.decimal(valor, fraccion: 0...1))
    }
}

// MARK: - Vista

struct FichaServidorMotorVista: View {
    let instancia: String
    @State private var almacen: AlmacenFichaServidorMotor
    @Environment(\.cerrarBrida) private var cerrar
    @State private var contexto = "0"
    @State private var paralelismo = "1"
    @State private var puerto = ""
    @State private var ttl = "300"
    @State private var razonamiento = false
    @State private var ssdOffload = false
    @State private var mtplxSMode = "off"
    @State private var arranque = false
    @State private var enVivo = true
    @State private var confirmandoApagado = false

    init(instancia: String, cliente: any ClienteAjustesMotor = BackendCliente(),
         fichaInicial: FichaServidorMotor? = nil) {
        self.instancia = instancia
        _almacen = State(initialValue: AlmacenFichaServidorMotor(instancia: instancia, cliente: cliente,
                                                                 fichaInicial: fichaInicial))
    }

    private var ficha: FichaServidorMotor? { almacen.ficha }
    private var ocupada: Bool { almacen.trabajando }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            cabecera
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    contenido
                    if !ArgumentosCaptura.registroDeFicha { panelRegistro }
                }
                .padding(.bottom, Estilo.espacioTarjeta)
            }
            .barrasEnMargenBrida()
            // Capturas: --ficha-registro pone el registro primero; se lee desde arriba.
            .defaultScrollAnchor(.top)
            if let aviso = almacen.aviso {
                Text(aviso)
                    .font(Estilo.ayuda)
                    .foregroundStyle(almacen.avisoEsError ? Estilo.estadoError : Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ficha-motor-aviso")
            }
            acciones
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 620, idealWidth: 760, minHeight: 560, idealHeight: 720)
        .accessibilityElement(children: .contain)
        .task {
            await almacen.cargar()
            sincronizarCampos()
            await almacen.cargarRegistro()
        }
        .task(id: instancia) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, enVivo else { continue }
                await almacen.cargarRegistro()
            }
        }
        .onChange(of: almacen.ficha) { _, _ in sincronizarCampos() }
        .dialogoBrida(
            tituloConmutacion,
            isPresented: Binding(
                get: { almacen.pendiente != nil },
                set: { if !$0 { almacen.cancelarPendiente() } }),
            mensaje: TextosZona02d.t("motores.ficha.confirmar-conmutar-mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("motores.ficha.confirmar-conmutar"), destructiva: true) {
                guard let pendiente = almacen.aceptarPendiente() else { return }
                Task { await almacen.ejecutarAceptada(pendiente) }
            })
        .dialogoBrida(
            TextosZona02d.t("motores.ficha.desactivar-auto"),
            isPresented: $confirmandoApagado,
            mensaje: ficha?.simulada == true
                ? TextosZona02d.t("motores.ficha.desactivar-auto-mensaje-simulada")
                : TextosZona02d.t("motores.ficha.desactivar-auto-mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("motores.ficha.parar-desactivar"), destructiva: true) {
                Task {
                    guard await almacen.aplicarAuto(arranque: false, reinicio: nil) else { return }
                    arranque = false
                }
            })
    }

    private var tituloConmutacion: String {
        guard let pendiente = almacen.pendiente else { return "" }
        return TextosZona02d.t(pendiente.enVuelo == 1 ? "motores.ficha.conmutar-con-uno" : "motores.ficha.conmutar-con-otros",
                               pendiente.version, FormatoNumeros.entero(pendiente.enVuelo))
    }

    private var cabecera: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(ficha?.nombre ?? TextosZona02d.t("comun.motor"))
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Text(subtitulo)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let ficha {
                if ficha.ajustes.razonamientoProfundo {
                    // Visible mientras está activo: el motor sirve Qwen4 repitiendo las capas núcleo (loop 3).
                    InsigniaBrida(TextosZona02d.t("motores.ficha.razonamiento-profundo"), tono: .activo)
                        .accessibilityIdentifier("ficha-motor-insignia-razonamiento")
                }
                InsigniaBrida(ficha.activa ? TextosZona02d.t("motores.ficha.en-marcha") : TextosZona02d.t("voz.tiempo-real.parado"),
                              tono: ficha.activa ? .activo : .desconocido)
            }
            Button(TextosZona02d.t("comun.cerrar")) { cerrar() }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02d.t("motores.ficha.cerrar-ficha"))
        }
    }

    private var subtitulo: String {
        guard let ficha else { return TextosZona02d.t("motores.servidores.ficha-titulo") }
        let puerto = TextosZona02d.t("motores.ficha.puerto", "\(ficha.puerto)")
        let version = ficha.versionActiva.map { TextosZona02d.t("motores.ficha.version", "\($0)") } ?? TextosZona02d.t("motores.ficha.sin-version")
        if ficha.simulada { return "\(version) · \(puerto)" }
        let motor = PresentacionEvento.motorPresentado(ficha.motor) ?? ficha.motor ?? TextosZona02d.t("motores.ficha.sin-motor")
        return "\(motor) · \(version) · \(puerto)"
    }

    @ViewBuilder
    private var contenido: some View {
        switch almacen.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02d.t("motores.ficha.cargando-seccion"), forma: .lineas)
        case let .error(causa):
            EstadoSinDatos(titulo: TextosZona02d.t("ficha-catalogo.leer-error"), causa: causa, esError: true) {
                Task { await almacen.cargar(); sincronizarCampos() }
            }
        case .listo:
            if let ficha {
                if ArgumentosCaptura.registroDeFicha {
                    // Solo para capturas: el registro y el autoarranque primero, sin desplazar la hoja.
                    panelRegistro
                    panelAuto(ficha)
                } else {
                    panelVersiones(ficha)
                    if ficha.motor?.lowercased() == "mtplx" || ficha.saludMtplx != nil {
                        panelSaludMTPLX(ficha)
                    }
                    panelAjustes(ficha)
                    panelAuto(ficha)
                }
            }
        }
    }

    // MARK: Versiones

    private func panelVersiones(_ ficha: FichaServidorMotor) -> some View {
        PanelBrida(titulo: TextosZona02d.t("plan-catalogo.version"),
                   detalle: TextosZona02d.t("motores.ficha.versiones-detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if ficha.versiones.count <= 1 {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(ficha.versionActiva.map { TextosZona02d.t("motores.ficha.instalada-version", "\($0)") }
                             ?? TextosZona02d.t("motores.ficha.sin-versiones"))
                            .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                        Spacer(minLength: 0)
                    }
                    Text(TextosZona02d.t("motores.ficha.instala-otra"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                } else {
                    ForEach(ficha.versiones) { version in
                        HStack(spacing: Estilo.espacioControl) {
                            IconoPixel(version.activa ? .aplicado : .vacio)
                                .foregroundStyle(version.activa ? Estilo.estadoActivo : Estilo.textoSecundario)
                                .accessibilityHidden(true)
                            Text(version.etiqueta)
                                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                            if version.activa {
                                Text(TextosZona02d.t("motores.ficha.activa")).font(Estilo.procedencia)
                                    .foregroundStyle(Estilo.estadoActivo)
                            }
                            if let detalle = version.detalle {
                                Text(detalle).font(Estilo.procedencia)
                                    .foregroundStyle(Estilo.textoSecundario)
                            }
                            Spacer(minLength: 0)
                            if !version.activa {
                                Button(TextosZona02d.t("motores.ficha.conmutar")) {
                                    Task { await almacen.pedirConmutar(version.id) }
                                }
                                .buttonStyle(.bridaSecundario)
                                .disabled(ocupada)
                                .accessibilityLabel(TextosZona02d.t("motores.ficha.conmutar-a", "\(version.etiqueta)"))
                            }
                        }
                        .accessibilityElement(children: .contain)
                    }
                }
            }
        }
    }

    // MARK: Ajustes

    private func panelAjustes(_ ficha: FichaServidorMotor) -> some View {
        PanelBrida(titulo: TextosZona02d.t("motores.ficha.ajustes-titulo"),
                   detalle: TextosZona02d.t("motores.ficha.ajustes-detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                        campo(TextosZona02d.t("motores.ficha.contexto"), texto: $contexto, ayuda: ayudaContexto(ficha))
                        campo(TextosZona02d.t("motores.ficha.paralelismo"), texto: $paralelismo, ayuda: TextosZona02d.t("motores.ficha.paralelismo-ayuda", "\(ficha.limites.paralelismoMax)"))
                        campo("TTL", texto: $ttl, ayuda: TextosZona02d.t("motores.ficha.ttl-ayuda"))
                        campoPuerto(ficha)
                    }
                    VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                        campo(TextosZona02d.t("motores.ficha.contexto"), texto: $contexto, ayuda: ayudaContexto(ficha))
                        campo(TextosZona02d.t("motores.ficha.paralelismo"), texto: $paralelismo, ayuda: TextosZona02d.t("motores.ficha.paralelismo-ayuda", "\(ficha.limites.paralelismoMax)"))
                        campo("TTL", texto: $ttl, ayuda: TextosZona02d.t("motores.ficha.ttl-ayuda"))
                        campoPuerto(ficha)
                    }
                }

                // MOTOR-RAPID: dos interruptores del motor rapid-mlx. Se guardan con «Guardar ajustes»; el backend
                // valida su semántica (razonamiento solo Qwen4, SSD explícito) y nunca los activa solo.
                InterruptorBrida(TextosZona02d.t("motores.ficha.razonamiento-interruptor"), activo: $razonamiento)
                    .accessibilityIdentifier("ficha-motor-razonamiento")
                Text(TextosZona02d.t("motores.ficha.razonamiento-ayuda"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                InterruptorBrida(TextosZona02d.t("motores.ficha.ssd-interruptor"), activo: $ssdOffload)
                    .accessibilityIdentifier("ficha-motor-ssd-offload")
                Text(TextosZona02d.t("motores.ficha.ssd-ayuda"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                if ficha.motor?.lowercased() == "mtplx" {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        EtiquetaBrida(TextosZona02e.t("app.vista-motores-ficha-servidor.modo-mtplx-s-mode"))
                        SelectorBrida(
                            opciones: ModoSMTPLX.allCases.map { ($0.rawValue, $0.etiqueta) },
                            seleccion: $mtplxSMode,
                            etiquetaAccesible: TextosZona02e.t("app.vista-motores-ficha-servidor.modo-mtplx-s-mode"))
                        .accessibilityIdentifier("ficha-motor-mtplx-s-mode")
                        Text(mensajeSMTPLX(mtplxSMode))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                        if ModoSMTPLX(rawValue: mtplxSMode) == nil {
                            Text(TextosBrida.texto("motores.mtplx.smode.noValido",
                                                   respaldo: "El valor guardado no es válido. Elige un modo antes de guardarlo."))
                                .font(Estilo.ayuda).foregroundStyle(Estilo.estadoDesconocido)
                                .accessibilityIdentifier("ficha-motor-mtplx-s-mode-invalido")
                        }
                    }
                }
                if let efectivo = ficha.efectivo {
                    Text(TextosZona02d.t("motores.ficha.en-marcha-ahora",
                                         numero(efectivo.contexto ?? 0),
                                         numero(efectivo.paralelismo ?? 0),
                                         numero(efectivo.ttlS ?? 0)))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    if let aviso = efectivo.contextoAviso {
                        Text(aviso)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoDesconocido)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("ficha-motor-contexto-aviso")
                    }
                } else if ficha.activa {
                    Text(TextosZona02d.t("motores.ficha.sin-config-en-marcha"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
    }

    private func panelSaludMTPLX(_ ficha: FichaServidorMotor) -> some View {
        PanelSaludMTPLX(salud: ficha.saludMtplx, ocupada: ocupada) {
            Task { await almacen.cargar() }
        }
    }

    private func campo(_ titulo: String, texto: Binding<String>, ayuda: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(titulo)
            CampoTextoBrida(titulo, texto: texto)
            Text(ayuda).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func campoPuerto(_ ficha: FichaServidorMotor) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02d.t("harness.columna-puerto"))
            if ficha.limites.puertoEditable {
                CampoTextoBrida(TextosZona02d.t("harness.columna-puerto"), texto: $puerto)
                Text(TextosZona02d.t("motores.ficha.entre", "\(ficha.limites.puertoMin)", "\(ficha.limites.puertoMax)"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            } else {
                Text("\(ficha.limites.puertoMin)")
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.textoEnfasis)
                Text(ficha.limites.motivoPuerto ?? TextosZona02d.t("motores.ficha.puerto-fijo"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func ayudaContexto(_ ficha: FichaServidorMotor) -> String {
        TextosZona02d.t("motores.ficha.contexto-ayuda", "\(numero(ficha.limites.contextoMax))", "\(ficha.limites.contextoFuente)")
    }

    // MARK: Autoarranque

    private func panelAuto(_ ficha: FichaServidorMotor) -> some View {
        PanelBrida(titulo: TextosZona02d.t("motores.ficha.auto-titulo"),
                   detalle: TextosZona02d.t("motores.ficha.auto-detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                InterruptorBrida(TextosZona02d.t("motores.ficha.auto-interruptor"), activo: Binding(
                    get: { arranque },
                    set: { nuevo in
                        if nuevo {
                            let anterior = arranque
                            arranque = true
                            Task {
                                // Si el backend rechaza el arranque, el interruptor
                                // vuelve a apagado en vez de enseñar un estado falso.
                                if !(await almacen.aplicarAuto(arranque: true, reinicio: nil)) {
                                    arranque = anterior
                                }
                            }
                        } else {
                            confirmandoApagado = true
                        }
                    }))
                .disabled(ocupada)
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(ficha.auto.reinicio ? .aplicado : .cabeDesconocido)
                        .foregroundStyle(ficha.auto.reinicio ? Estilo.estadoActivo : Estilo.estadoDesconocido)
                        .accessibilityHidden(true)
                    Text(ficha.auto.reinicio
                         ? TextosZona02d.t("motores.ficha.reinicio-auto", "\(ficha.auto.origenReinicio)")
                         : TextosZona02d.t("motores.ficha.sin-reinicio"))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    if let motivo = ficha.auto.motivoReinicio {
                        Text(motivo)
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(ficha.auto.reinicio
                                    ? TextosZona02d.t("motores.ficha.reinicio-auto-activo", "\(ficha.auto.origenReinicio)")
                                    : TextosZona02d.t("motores.ficha.sin-reinicio-accesible"))
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02d.t("salud.comprobar-ahora")) { Task { await almacen.vigilar() } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(ocupada)
                        .accessibilityLabel(TextosZona02d.t("motores.ficha.comprobar-accesible"))
                        .tooltipBrida(TextosZona02d.t("motores.ficha.vigilante-tooltip"))
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: Registro

    private var panelRegistro: some View {
        PanelBrida(titulo: TextosZona02d.t("motores.ficha.registro-titulo"),
                   detalle: TextosZona02d.t("motores.ficha.registro-detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioControl) {
                    Button(enVivo ? TextosZona02d.t("estudio.video.pausar") : TextosZona02d.t("motores.ficha.seguir-vivo")) { enVivo.toggle() }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(enVivo ? TextosZona02d.t("motores.ficha.pausar-registro") : TextosZona02d.t("motores.ficha.seguir-registro"))
                    Button(TextosZona02d.t("motores.ficha.abrir-finder")) {
                        guard let ruta = almacen.rutaRegistro, !ruta.isEmpty else { return }
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ruta)])
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(almacen.rutaRegistro?.isEmpty ?? true)
                    Spacer(minLength: 0)
                    if let ruta = almacen.rutaRegistro {
                        Text(TextosZona02d.t("motores.ficha.registro-motor"))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .lineLimit(1).tooltipBrida(ruta)
                    }
                }
                if let error = almacen.errorRegistro {
                    Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                } else if almacen.lineas.isEmpty {
                    Text(TextosZona02d.t("motores.ficha.registro-vacio"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(almacen.lineas) { linea in
                                    Text(linea.texto)
                                        .font(Estilo.mono(11))
                                        .foregroundStyle(Estilo.textoCuerpo)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(linea.id)
                                }
                            }
                            .padding(.vertical, Estilo.espacioMicro)
                        }
                        // Con pocas líneas se lee desde arriba; con un registro largo, desde el final.
                        .defaultScrollAnchor(almacen.lineas.count > 8 ? .bottom : .top)
                        .barrasBrida()
                        .frame(minHeight: 150, maxHeight: 260)
                        .accessibilityIdentifier("ficha-motor-registro")
                        .onChange(of: almacen.lineas.count) { _, _ in
                            guard enVivo, let ultima = almacen.lineas.last else { return }
                            proxy.scrollTo(ultima.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    // MARK: Acciones y campos

    private var acciones: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02d.t("motores.ficha.guardar-ajustes")) {
                Task {
                    _ = await almacen.guardar(contexto: contexto, paralelismo: paralelismo,
                                               puerto: puerto, ttl: ttl,
                                               razonamiento: razonamiento, ssdOffload: ssdOffload,
                                               mtplxSMode: modoSMTPLXAGuardar(
                                                   motor: ficha?.motor, seleccion: mtplxSMode,
                                                   guardado: ficha?.ajustes.mtplxSMode ?? "off"),
                                               auto: nil)
                }
            }
            .buttonStyle(.bridaPrimario)
            .disabled(ocupada || ficha == nil)
            .accessibilityLabel(TextosZona02d.t("motores.ficha.guardar-accesible"))
            if let ficha, ficha.activa {
                Text(TextosZona02d.t("motores.ficha.se-aplican-al-reiniciar"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            Spacer(minLength: 0)
            Button(TextosZona02d.t("ux.volver-a-leer")) { Task { await almacen.cargar(); sincronizarCampos() } }
                .buttonStyle(.bridaSecundario)
                .disabled(ocupada)
        }
    }

    private func sincronizarCampos() {
        guard let ficha else { return }
        contexto = FormatoNumeros.entero(ficha.ajustes.contexto)
        paralelismo = String(ficha.ajustes.paralelismo)
        puerto = String(ficha.ajustes.puerto)
        ttl = String(ficha.ajustes.ttlS)
        razonamiento = ficha.ajustes.razonamientoProfundo
        ssdOffload = ficha.ajustes.ssdOffload
        mtplxSMode = ficha.ajustes.mtplxSMode
        arranque = ficha.auto.arranque
    }

    private func numero(_ valor: Int) -> String {
        FormatoNumeros.entero(valor)
    }
}

private func mensajeSMTPLX(_ modo: String) -> String {
    switch ModoSMTPLX(rawValue: modo) {
    case .off:
        TextosBrida.texto("motores.mtplx.smode.desactivado",
                          respaldo: "Desactivado conserva la decodificación exacta y sin pérdidas. Estándar y Extremo pueden ser más rápidos, con pérdida. Solo se aplican a MTPLX al reiniciar.")
    case .standard, .extreme:
        TextosBrida.texto("motores.mtplx.smode.conPerdida",
                          respaldo: "Más rápido, con pérdida. Solo se aplica a MTPLX al reiniciar.")
    case nil:
        TextosBrida.texto("motores.mtplx.smode.guardadoNoValido",
                          respaldo: "El modo de MTPLX guardado no es válido; elige Desactivado, Estándar o Extremo.")
    }
}
