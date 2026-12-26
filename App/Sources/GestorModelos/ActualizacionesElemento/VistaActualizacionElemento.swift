//
//  VistaActualizacionElemento.swift — versión, canal, impacto, historial y vuelta atrás
//
//  Un bloque por elemento (motor, runtime, nodo o modelo). Vive dentro del panel
//  de su sección o de una hoja de Inventario: no trae superficie propia para no
//  anidar paneles. La preparación enseña el impacto antes de aplicar; el
//  progreso se consulta mientras la operación está viva y la vuelta atrás se
//  nombra con su mensaje real.
//

import GestorModelosCore
import SwiftUI

enum PresentacionActualizacionElemento {
    struct DecisionManual {
        let habilitada: Bool
        let motivo: String?
    }

    static func versionDisponible(contrato: String?, detectada: String?) -> String? {
        contrato ?? detectada
    }

    static func estadoVisible(contrato: String, versionDetectada: String?) -> String {
        guard contrato == "sin_datos", versionDetectada != nil else {
            return ElementoActualizable.estadoVisible(contrato: contrato)
        }
        return TextosZona02a.t("actualizacion.estado.disponible")
    }

    static func accionManual(accion: AccionElementoActualizable?, versionDetectada: String?,
                             automaticoAutorizado: Bool, fijado: Bool) -> DecisionManual {
        guard !fijado else {
            return .init(habilitada: false,
                         motivo: TextosZona02a.t("actualizacion.accion.canal-fijado"))
        }
        let motivoManual = TextosZona02a.t("actualizacion.accion.manual-sin-autorizacion")
        if accion?.habilitada == true {
            return .init(habilitada: true,
                         motivo: versionDetectada != nil && !automaticoAutorizado ? motivoManual : nil)
        }
        let motivo = accion?.motivo ?? TextosZona02a.t("actualizacion.accion.sin-motivo")
        guard versionDetectada != nil, !automaticoAutorizado else {
            return .init(habilitada: false, motivo: motivo)
        }
        return .init(habilitada: true, motivo: motivoManual)
    }

    static func tituloAccionAutomatica(autorizada: Bool) -> String {
        autorizada ? TextosZona02a.t("actualizacion.accion.desactivar") : TextosZona02a.t("actualizacion.accion.activar-con-brida")
    }

    static func ayudaAccionAutomatica(autorizada: Bool) -> String {
        autorizada
            ? TextosZona02a.t("actualizacion.accion.ayuda.desactivar")
            : TextosZona02a.t("actualizacion.accion.ayuda.activar")
    }
}

private extension ElementoActualizable {
    static func estadoVisible(contrato: String) -> String {
        switch contrato {
        case "al_dia": TextosZona02a.t("actualizacion.estado.al-dia")
        case "actualizacion": TextosZona02a.t("actualizacion.estado.disponible")
        case "sin_datos": TextosZona02a.t("actualizacion.estado.sin-datos")
        case "fijado": TextosZona02a.t("actualizacion.estado.fijado")
        case "reciente": TextosZona02a.t("actualizacion.estado.reciente")
        case "retirado": TextosZona02a.t("actualizacion.estado.retirado")
        case "requiere_cuenta": TextosZona02a.t("actualizacion.estado.requiere-cuenta")
        case "sin_origen": TextosZona02a.t("actualizacion.estado.sin-origen")
        case "bloqueado": TextosZona02a.t("actualizacion.estado.bloqueado")
        case "error": TextosZona02a.t("actualizacion.estado.error")
        default: PalabrasServicio.texto(contrato)
        }
    }
}

/// Qué modelos toca una actualización, con el inventario real de la app.
enum ModelosAfectadosActualizacion {
    /// Nombres atribuibles. Vacío cuando no hay ninguno o cuando la categoría
    /// no se reparte por modelos concretos: entonces manda `nota`.
    static func nombres(_ elemento: ElementoActualizable, inventario: [FilaModelo]) -> [String] {
        switch elemento.categoria {
        case .motor:
            let ident = elemento.id.hasPrefix("motor:")
                ? String(elemento.id.dropFirst("motor:".count)) : elemento.id
            return inventario
                .filter { $0.modelo.motor == ident || $0.modelo.motorElegido == ident }
                .map { PresentacionEvento.nombreInventario($0.modelo.nombre).nombre }
        case .modelo:
            return [elemento.nombre]
        case .runtime, .nodo:
            return []
        }
    }

    /// Una línea para cuando no hay nombres que listar.
    static func nota(_ elemento: ElementoActualizable) -> String {
        switch elemento.categoria {
        case .motor: TextosZona02a.t("actualizacion.afectados.ninguno-motor")
        case .runtime: TextosZona02a.t("actualizacion.afectados.compartido-runtime")
        case .nodo: TextosZona02a.t("actualizacion.afectados.flujos-nodo")
        case .modelo: elemento.nombre
        }
    }
}

struct VistaActualizacionElemento: View {
    let elemento: ElementoActualizable
    let almacen: AlmacenActualizacionesElemento
    var inventario: [FilaModelo] = []
    var mostrarNombre = true
    var versionDetectada: String?

    private var versionDisponible: String? {
        PresentacionActualizacionElemento.versionDisponible(
            contrato: elemento.versionDisponible, detectada: versionDetectada)
    }

    private var estadoVisible: String {
        if elemento.estado == "sin_datos", versionDetectada != nil {
            return PresentacionActualizacionElemento.estadoVisible(
                contrato: elemento.estado, versionDetectada: versionDetectada)
        }
        return elemento.estadoVisible
    }

    @State private var historialAbierto = false

    private var preparando: Bool {
        almacen.elementoPreparado == elemento.id && almacen.fasePreparacion == .preparada
    }

    private var resultado: RespuestaAplicarElemento? {
        guard almacen.elementoPreparado == elemento.id, let resultado = almacen.resultado,
              almacen.faseAplicacion == .terminada || almacen.faseAplicacion.esError,
              resultado.elemento == nil || resultado.elemento == elemento.id
        else { return nil }
        return resultado
    }

    private var estaAplicando: Bool {
        almacen.aplicandoElemento == elemento.id && almacen.faseAplicacion.trabajando
    }

    private var errorLocal: String? {
        guard almacen.elementoPreparado == elemento.id else { return nil }
        if let error = almacen.errorPreparacion { return error }
        if almacen.faseAplicacion.esError { return almacen.errorAplicacion }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if mostrarNombre { cabecera } else { insignias }
            versiones
            acciones
            politica
            if estaAplicando { progreso }
            if let resultado { desenlace(resultado) }
            // Con la operación viva manda el progreso: el impacto ya está confirmado.
            if preparando, !estaAplicando { impacto }
            // Un resultado ya nombra su error; el bloque suelto es para lo que no llegó a resultado.
            if let errorLocal, resultado == nil { mensajeError(errorLocal) }
            historial
        }
        .padding(.vertical, Estilo.espacioMicro)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("actualizacion.accesible.elemento", elemento.nombre))
    }

    // MARK: Cabecera y versiones

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(nombreVisible)
                    .font(Estilo.mono(13))
                    .foregroundStyle(Estilo.texto)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                InsigniaBrida(estadoVisible, tono: tonoEstado)
                if almacen.simulacion {
                    InsigniaBrida(TextosZona02a.t("actualizacion.simulacion"), tono: .neutro)
                        .tooltipBrida(TextosZona02a.t("actualizacion.simulacion.tooltip"))
                }
                Spacer(minLength: 0)
                BotonFichaUniversal(
                    entidad: IdFichaUniversal(
                        tipo: .actualizacion,
                        referencia: elemento.id.hasPrefix("\(elemento.categoria.rawValue):")
                            ? elemento.id : "\(elemento.categoria.rawValue):\(elemento.id)",
                        titulo: nombreVisible),
                    compacto: true)
            }
            Text(elemento.seccion ?? elemento.categoria.titulo)
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
            explicacion
        }
    }

    /// Por qué está así: qué le falta, qué versión no se pudo poner y cuál sigue funcionando.
    @ViewBuilder
    private var explicacion: some View {
        if let detalle = elemento.detalle, !detalle.isEmpty {
            Text(TextoLegible.limpiar(detalle))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Los entornos MLX llegan con la ruta completa; se enseña su cola y la ruta queda en el tooltip.
    private var nombreVisible: String {
        let nombre = elemento.nombre
        guard elemento.categoria == .runtime, nombre.hasPrefix("MLX · /") else { return nombre }
        let ruta = String(nombre.dropFirst("MLX · ".count))
        let cola = ruta.split(separator: "/").suffix(3).joined(separator: "/")
        return "MLX · " + cola
    }

    /// Sin nombre duplicado: la fila que abre el detalle ya lo dice. La autorización
    /// vive en su fila de política, una sola vez.
    private var insignias: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                InsigniaBrida(estadoVisible, tono: tonoEstado)
                if almacen.simulacion { InsigniaBrida(TextosZona02a.t("actualizacion.simulacion"), tono: .neutro) }
                Spacer(minLength: 0)
            }
            explicacion
        }
    }

    private var versiones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            FilaClaveValor(TextosZona02a.t("actualizacion.dato.instalada"), elemento.versionInstalada ?? TextosZona02a.t("comun.sin-dato"), anchoClave: 110)
                .tooltipBrida(elemento.id)
            FilaClaveValor(TextosZona02a.t("actualizacion.dato.disponible"), versionDisponible.map(TextoLegible.limpiar) ?? TextosZona02a.t("comun.sin-dato"),
                           anchoClave: 110)
            HStack(spacing: Estilo.espacioControl) {
                Text(TextosZona02a.t("actualizacion.canal.titulo"))
                    .font(Estilo.etiqueta).tracking(Estilo.seguimientoEtiqueta)
                    .foregroundStyle(Estilo.textoSecundario)
                    .frame(width: Estilo.escalado(110), alignment: .leading)
                MenuAccionesBrida(
                    canalMenuTitulo,
                    acciones: CanalElementoActualizable.allCases.map { canal in
                        AccionMenuBrida(titulo: canal.titulo,
                                        habilitada: canal != .fijado || elemento.versionInstalada != nil,
                                        marcada: elemento.canal == canal.rawValue) {
                            elegirCanal(canal)
                        }
                    })
                    .disabled(almacen.hayOperacion || almacen.guardandoPolitica)
                    .accessibilityLabel(TextosZona02a.t("actualizacion.canal.accesible", elemento.nombre, canalMenuTitulo))
                if elemento.esFijado, let fijada = elemento.versionFijada {
                    Text(TextosZona02a.t("zona02a.actualizacioneselementovistaactu.001", String(describing: (fijada))))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                if let comprobado = fechaLegible(elemento.comprobado) {
                    Spacer(minLength: Estilo.espacioControl)
                    Text(TextosZona02a.t("actualizacion.comprobado", comprobado))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(1)
                }
            }
        }
    }

    /// El backend publica el momento como ISO o como epoch (segundos); se enseña igual.
    private func fechaLegible(_ valor: TextoFlexible?) -> String? {
        guard let texto = valor?.texto, !texto.isEmpty else { return nil }
        if let epoch = Double(texto) { return FormatoNumeros.fecha(Date(timeIntervalSince1970: epoch)) }
        return FormatoNumeros.fecha(texto: texto)
    }

    private var canalMenuTitulo: String {
        let base = elemento.canalVisible.titulo
        if elemento.esFijado, let fijada = elemento.versionFijada { return "\(base) · \(fijada)" }
        return base
    }

    private func elegirCanal(_ canal: CanalElementoActualizable) {
        guard canal.rawValue != elemento.canal else { return }
        Task { await almacen.cambiarCanal(elemento, canal: canal) }
    }

    // MARK: Acciones

    private var acciones: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            FlujoBrida(espacio: Estilo.espacioControl) {
                botonComprobar
                botonAccion(.actualizar)
                botonAccion(.revertir)
                botonHistorial
            }
            if elemento.categoria == .motor, let motivo = decisionAccionManual.motivo {
                Text(TextoLegible.limpiar(motivo))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, Estilo.espacioMicro)
    }

    private var decisionAccionManual: PresentacionActualizacionElemento.DecisionManual {
        PresentacionActualizacionElemento.accionManual(
            accion: elemento.accion(AccionActualizacionElemento.actualizar.rawValue),
            versionDetectada: versionDisponible,
            automaticoAutorizado: automaticoAutorizado,
            fijado: elemento.esFijado)
    }

    private var botonComprobar: some View {
        let accion = elemento.accion("comprobar")
        let disponible = accion?.habilitada ?? true
        return Button(almacen.comprobando ? TextosZona02a.t("comun.buscando") : TextosZona02a.t("comun.buscar-actualizaciones")) {
            Task { await almacen.comprobar(elemento.categoria) }
        }
        .buttonStyle(.bridaSecundario)
        .disabled(!disponible || almacen.comprobando || almacen.hayOperacion)
        .tooltipBrida(disponible
            ? TextosZona02a.t("actualizacion.comprobar.tooltip", elemento.categoria.pluralEnMinuscula)
            : (accion?.motivo ?? TextosZona02a.t("actualizacion.comprobar.propio")))
        .accessibilityLabel(TextosZona02a.t("actualizacion.buscar.accesible-elemento", elemento.nombre))
    }

    @ViewBuilder
    private func botonAccion(_ accion: AccionActualizacionElemento) -> some View {
        let declarada = elemento.accion(accion.rawValue)
        // En la app de pruebas el backend simula la preparación: se puede enseñar el
        // impacto aunque el elemento esté al día, siempre que no esté fijado. La
        // respuesta lleva «Simulación» y no toca el equipo.
        let simulado = almacen.simulacion && accion == .actualizar && !elemento.esFijado
        let decisionManual = accion == .actualizar
            ? decisionAccionManual
            : .init(habilitada: declarada?.habilitada ?? false, motivo: declarada?.motivo)
        let disponible = accion == .actualizar ? decisionManual.habilitada
            : (declarada?.habilitada ?? false)
        let habilitada = disponible || simulado
        Button(accion.titulo) {
            Task { await almacen.preparar(elemento, accion: accion) }
        }
        .buttonStyle(.bridaSecundario)
        .disabled(!habilitada || almacen.hayOperacion)
        .tooltipBrida(disponible ? (decisionManual.motivo ?? ayuda(accion))
            : simulado ? TextosZona02a.t("actualizacion.accion.simulada")
            : (decisionManual.motivo ?? TextosZona02a.t("actualizacion.accion.no-disponible")))
        .accessibilityLabel(TextosZona02a.t("actualizacion.accion.etiqueta", accion.titulo, elemento.nombre))
    }

    private func ayuda(_ accion: AccionActualizacionElemento) -> String {
        switch accion {
        case .actualizar: TextosZona02a.t("actualizacion.ayuda.actualizar")
        case .revertir: TextosZona02a.t("actualizacion.ayuda.revertir")
        case .activar: TextosZona02a.t("actualizacion.ayuda.activar")
        case .desactivar: TextosZona02a.t("actualizacion.ayuda.desactivar")
        }
    }

    private var botonHistorial: some View {
        Button(historialAbierto ? TextosZona02a.t("actualizacion.accion.ocultar-historial") : TextosZona02a.t("actualizacion.accion.historial")) {
            historialAbierto.toggle()
            if historialAbierto {
                Task { await almacen.cargarHistorial(elemento.id) }
            }
        }
        .buttonStyle(.bridaSecundario)
        .accessibilityLabel(TextosZona02a.t("actualizacion.historial.accesible", elemento.nombre))
    }

    // MARK: Política automática

    @ViewBuilder
    private var politica: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            ReglaBrida()
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02a.t("actualizacion.politica.titulo"))
                if let autorizacion = elemento.autorizacion {
                    InsigniaBrida(autorizacion.titulo, tono: tonoAutorizacion(autorizacion.estado))
                        .tooltipBrida(autorizacion.motivo ?? autorizacion.titulo)
                }
                Spacer(minLength: 0)
                if !elemento.esFijado {
                    if automaticoAutorizado {
                        Button(PresentacionActualizacionElemento.tituloAccionAutomatica(autorizada: true)) {
                            Task { await almacen.desactivarAutomatico(elemento) }
                        }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.hayOperacion || almacen.guardandoPolitica)
                        .accessibilityLabel(TextosZona02a.t("actualizacion.politica.desactivar-accesible", elemento.nombre))
                    } else {
                        // También cuando la política está encendida sin firma: el alta es la que autoriza.
                        Button(PresentacionActualizacionElemento.tituloAccionAutomatica(autorizada: false)) {
                            Task { await almacen.prepararAutomatico(elemento) }
                        }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.hayOperacion || almacen.guardandoPolitica)
                        .accessibilityLabel(TextosZona02a.t("actualizacion.politica.activar-accesible", elemento.nombre))
                    }
                }
            }
            ayudaPolitica
            errorPolitica
            if almacen.elementoPolitica == elemento.id, almacen.fasePolitica == .esperandoConfirmacion,
               let pendiente = almacen.confirmacionPolitica,
               let huella = pendiente.confirmacion?.huella {
                confirmacionPolitica(huella: huella)
            }
        }
    }

    @ViewBuilder
    private var ayudaPolitica: some View {
        if !automaticoAutorizado, !elemento.esFijado {
            Text(PresentacionActualizacionElemento.ayudaAccionAutomatica(autorizada: false))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var errorPolitica: some View {
        Text(mensajeErrorPolitica)
            .font(Estilo.ayuda)
            .foregroundStyle(mensajeErrorPolitica.isEmpty ? Estilo.textoSecundario : Estilo.estadoError)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var mensajeErrorPolitica: String {
        guard almacen.elementoPolitica == elemento.id,
              let error = almacen.errorPolitica, !error.isEmpty else { return "" }
        return ErrorLegible.legible(error)
    }

    /// Con estado publicado manda la autorización real; sin él, el valor de la política.
    private var automaticoAutorizado: Bool {
        guard let estado = elemento.autorizacion?.estado else { return elemento.automatico }
        return estado == "autorizada"
    }

    private func confirmacionPolitica(huella: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            Text(TextosZona02a.t("actualizacion.politica.confirmar"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .tooltipBrida(TextosZona02a.t("actualizacion.politica.confirmar-tooltip"))
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02a.t("actualizacion.politica.firmar")) {
                    let humana = ConfirmacionHumana.trasClicExplicito(
                        accion: AccionFirmableBrida.actualizacionesPolitica.rawValue, huella: huella)
                    Task { await almacen.confirmarAutomatico(confirmacion: humana) }
                }
                .buttonStyle(.bridaPrimario)
                .accessibilityLabel(TextosZona02a.t("actualizacion.politica.firmar-accesible", elemento.nombre))
                Button(TextosZona02a.t("comun.cancelar")) { almacen.descartarConfirmacionPolitica() }
                    .buttonStyle(.bridaSecundario)
            }
        }
    }

    // MARK: Progreso y desenlace

    private var progreso: some View {
        let fase = almacen.progreso?.faseVisible ?? TextosZona02a.t("actualizacion.progreso.preparando")
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            ReglaBrida()
            HStack(spacing: Estilo.espacioControl) {
                barraFases
                    .accessibilityHidden(true)
                Text(fase).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    // El detalle del backend repite la fase: vive en el tooltip.
                    .tooltipBrida(almacen.progreso?.detalle.map(TextoLegible.limpiar))
                Spacer(minLength: 0)
                if almacen.cancelacionPedida {
                    InsigniaBrida(TextosZona02a.t("actualizacion.cancelacion.pedida"), tono: .trabajando)
                } else {
                    Button(TextosZona02a.t("comun.cancelar")) { Task { await almacen.cancelarOperacion() } }
                        .buttonStyle(.bridaSecundario)
                        .tooltipBrida(TextosZona02a.t("actualizacion.cancelacion.tooltip"))
                        .accessibilityLabel(TextosZona02a.t("actualizacion.cancelacion.accesible", elemento.nombre))
                }
            }
            if let error = almacen.errorCancelacion {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .padding(.vertical, Estilo.espacioMicro)
    }

    /// Tres pasos reales del backend, sin inventar un porcentaje que no publica.
    private var faseIndice: Int {
        switch almacen.progreso?.fase {
        case "instantanea": 0
        case "ejecutando": 1
        case "verificando": 2
        case "terminado", "fallido", "revertido", "cancelado": 3
        default: -1
        }
    }

    private var barraFases: some View {
        HStack(spacing: Estilo.espacioMicro) {
            ForEach(0..<3, id: \.self) { paso in
                Rectangle()
                    .fill(paso <= faseIndice ? Estilo.acento : Estilo.rellenoHover)
                    .frame(width: 44, height: 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02a.t("actualizacion.progreso.accesible"))
        .accessibilityValue(almacen.progreso?.faseVisible ?? TextosZona02a.t("actualizacion.progreso.preparando"))
    }

    @ViewBuilder
    private func desenlace(_ resultado: RespuestaAplicarElemento) -> some View {
        let fallo = resultado.revertido || almacen.faseAplicacion.esError
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            ReglaBrida()
            HStack(spacing: Estilo.espacioControl) {
                InsigniaBrida(tituloDesenlace(resultado), tono: fallo ? .error : .activo)
                    .tooltipBrida(resultado.revertido ? TextosZona02a.t("actualizacion.desenlace.instantanea-tooltip") : "")
                Spacer(minLength: 0)
            }
            if case let .fallo(_, mensaje) = resultado.error {
                Text(frase(mensaje))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // La vuelta atrás ya lo cuenta su mensaje: repetir los efectos sobra.
            if !resultado.revertido {
                ForEach(resultado.efectos, id: \.self) { efecto in
                    Text(TextosZona02a.t("zona02a.actualizacioneselementovistaactu.002", String(describing: (TextoLegible.limpiar(efecto)))))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(TextosZona02a.t("actualizacion.desenlace.entendido")) { almacen.limpiarResultado() }
                .buttonStyle(.bridaSecundario)
        }
        .accessibilityElement(children: .contain)
    }

    /// Un mensaje suelto del backend se pinta como frase: la primera letra, en mayúscula.
    private func frase(_ texto: String) -> String {
        let limpio = TextoLegible.limpiar(texto)
        guard let primera = limpio.first, primera.isLowercase else { return limpio }
        return primera.uppercased() + limpio.dropFirst()
    }

    private func tituloDesenlace(_ resultado: RespuestaAplicarElemento) -> String {
        if resultado.cancelado { return TextosZona02a.t("actualizacion.desenlace.cancelado") }
        if resultado.revertido { return TextosZona02a.t("actualizacion.desenlace.revertido") }
        switch resultado.estado {
        case "completado", "al_dia", "parcial": return TextosZona02a.t("actualizacion.desenlace.aplicado")
        case "aceptado": return TextosZona02a.t("actualizacion.desenlace.en-marcha")
        default: return TextosZona02a.t("actualizacion.desenlace.fallo")
        }
    }

    // MARK: Impacto antes de aplicar

    @ViewBuilder
    private var impacto: some View {
        if let prep = almacen.preparacion, let confirmacion = prep.confirmacion {
            let datos = prep.impacto
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                ReglaBrida()
                EtiquetaBrida(TextosZona02a.t("actualizacion.impacto.titulo"))
                FilaClaveValor(TextosZona02a.t("actualizacion.impacto.version"), versionTexto(datos), anchoClave: 110)
                FilaClaveValor(TextosZona02a.t("actualizacion.impacto.tamano"), datos?.bytes.map(FormatoNumeros.bytes) ?? TextosZona02a.t("actualizacion.impacto.sin-descarga"),
                               anchoClave: 110)
                FilaClaveValor(TextosZona02a.t("actualizacion.impacto.se-reinicia"), serviciosTexto(datos), anchoClave: 110)
                modelosAfectados
                if let conserva = datos?.conserva, !conserva.isEmpty {
                    FilaClaveValor(TextosZona02a.t("actualizacion.impacto.se-conserva"), TextoLegible.limpiar(conserva), anchoClave: 110)
                }
                if let snapshot = prep.snapshot, snapshot.seCreara, let contenido = snapshot.contenido {
                    FilaClaveValor(TextosZona02a.t("actualizacion.impacto.instantanea"), TextoLegible.limpiar(contenido), anchoClave: 110)
                }
                if let requisitos = datos?.requisitos,
                   !requisitos.anadidos.isEmpty || !requisitos.quitados.isEmpty {
                    FilaClaveValor(TextosZona02a.t("actualizacion.impacto.requisitos"), requisitosTexto(requisitos), anchoClave: 110)
                }
                ForEach(prep.efectos, id: \.self) { efecto in
                    Text(TextosZona02a.t("zona02a.actualizacioneselementovistaactu.002", String(describing: (TextoLegible.limpiar(efecto)))))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Estilo.espacioControl) {
                    Button(TextosZona02a.t("actualizacion.impacto.confirmar")) {
                        let accion = almacen.accionPreparada ?? .actualizar
                        let humana = ConfirmacionHumana.trasClicExplicito(
                            accion: AlmacenActualizacionesElemento.accionFirma(
                                categoria: elemento.categoria.rawValue, accion: accion),
                            huella: confirmacion.huella)
                        Task { await almacen.confirmar(confirmacion: humana) }
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(almacen.hayOperacion)
                    .accessibilityLabel(TextosZona02a.t("actualizacion.impacto.confirmar-accesible", elemento.nombre))
                    Button(TextosZona02a.t("comun.cancelar")) { almacen.descartarPreparacion() }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.hayOperacion)
                }
                .padding(.top, Estilo.espacioMicro)
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// Recuento y desplegable: los nombres en una sola fila ocupaban seis líneas a 1100.
    @ViewBuilder
    private var modelosAfectados: some View {
        let nombres = ModelosAfectadosActualizacion.nombres(elemento, inventario: inventario)
        if nombres.isEmpty {
            FilaClaveValor(TextosZona02a.t("actualizacion.impacto.modelos-afectados"), ModelosAfectadosActualizacion.nota(elemento),
                           anchoClave: 110)
        } else if nombres.count == 1, let unico = nombres.first {
            FilaClaveValor(TextosZona02a.t("actualizacion.impacto.modelo-afectado"), unico, anchoClave: 110)
        } else {
            DesplegableBrida(TextosZona02a.t("actualizacion.impacto.n-modelos", "\(nombres.count)")) {
                Text(nombres.joined(separator: ", "))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func versionTexto(_ datos: ImpactoElementoActualizacion?) -> String {
        let de = datos?.de?.texto ?? elemento.versionInstalada ?? TextosZona02a.t("comun.sin-dato")
        let a = datos?.a?.texto ?? elemento.versionDisponible ?? TextosZona02a.t("comun.sin-dato")
        return TextosZona02a.t("actualizacion.impacto.version-de-a", de, a)
    }

    private func serviciosTexto(_ datos: ImpactoElementoActualizacion?) -> String {
        guard datos?.reinicio == true else { return TextosZona02a.t("actualizacion.impacto.nada") }
        switch elemento.categoria {
        case .motor: return TextosZona02a.t("actualizacion.impacto.servicio-motor")
        case .runtime: return TextosZona02a.t("actualizacion.impacto.procesos-runtime")
        case .nodo: return TextosZona02a.t("actualizacion.impacto.comfyui-nodo")
        case .modelo: return TextosZona02a.t("actualizacion.impacto.nada")
        }
    }

    private func requisitosTexto(_ requisitos: RequisitosImpactoActualizacion) -> String {
        var partes: [String] = []
        if !requisitos.anadidos.isEmpty { partes.append(TextosZona02a.t("actualizacion.impacto.requisitos-anade", "\(requisitos.anadidos.count)")) }
        if !requisitos.quitados.isEmpty { partes.append(TextosZona02a.t("actualizacion.impacto.requisitos-quita", "\(requisitos.quitados.count)")) }
        let texto = partes.joined(separator: " · ")
        return requisitos.instalados == false ? TextosZona02a.t("actualizacion.impacto.requisitos-solo-compara", texto) : texto
    }

    // MARK: Historial y error

    @ViewBuilder
    private var historial: some View {
        if historialAbierto {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                EtiquetaBrida(TextosZona02a.t("actualizacion.historial.titulo"))
                if let error = almacen.errorHistorial {
                    Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                } else if almacen.historialCargando == elemento.id, almacen.historial(elemento.id) == nil {
                    Text(TextosZona02a.t("actualizacion.historial.leyendo")).font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                } else if let entradas = almacen.historial(elemento.id), !entradas.isEmpty {
                    ForEach(entradas) { entrada in
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            Text(entrada.creado.map { FormatoNumeros.fecha(texto: $0) } ?? TextosZona02a.t("actualizacion.historial.sin-fecha"))
                                .font(Estilo.mono(11)).foregroundStyle(Estilo.textoEnfasis)
                                .frame(width: Estilo.escalado(150), alignment: .leading)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(motivoHistorial(entrada))
                                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                                    .lineLimit(2)
                                if entrada.ilegible == true {
                                    Text(TextosZona02a.t("actualizacion.historial.ilegible"))
                                        .font(Estilo.procedencia).foregroundStyle(Estilo.estadoError)
                                }
                            }
                        }
                    }
                } else {
                    Text(TextosZona02a.t("actualizacion.historial.vacio"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
            .padding(.top, Estilo.espacioMicro)
            .accessibilityElement(children: .contain)
        }
    }

    private func motivoHistorial(_ entrada: SnapshotElementoActualizacion) -> String {
        var partes: [String] = []
        if let motivo = entrada.motivo { partes.append(TextoLegible.limpiar(motivo)) }
        if let de = entrada.de?.texto { partes.append(TextosZona02a.t("actualizacion.historial.de", de)) }
        if let versiones = entrada.versiones, !versiones.isEmpty {
            partes.append(TextosZona02a.t("actualizacion.historial.n-versiones", "\(versiones.count)"))
        }
        if let dists = entrada.dists { partes.append(TextosZona02a.t("actualizacion.historial.n-paquetes", "\(dists)")) }
        if let nodos = entrada.nodos { partes.append(TextosZona02a.t("actualizacion.historial.n-nodos", "\(nodos)")) }
        return partes.isEmpty ? entrada.id : partes.joined(separator: " · ")
    }

    private func mensajeError(_ texto: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            InsigniaBrida(TextosZona02a.t("comun.no-se-pudo"), tono: .error)
            Text(frase(texto)).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(TextosZona02a.t("comun.cerrar")) { almacen.limpiarResultado(); almacen.descartarPreparacion() }
                .buttonStyle(.bridaSecundario)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Tonos

    private var tonoEstado: InsigniaBrida.Tono {
        if elemento.estado == "sin_datos", versionDetectada != nil {
            return InsigniaBrida.Tono.aviso
        }
        return switch elemento.estado {
        case "actualizacion", "reciente": InsigniaBrida.Tono.novedad
        case "error", "retirado", "requiere_cuenta", "sin_origen", "bloqueado": InsigniaBrida.Tono.error
        case "al_dia": InsigniaBrida.Tono.activo
        default: InsigniaBrida.Tono.desconocido
        }
    }

    private func tonoAutorizacion(_ estado: String) -> InsigniaBrida.Tono {
        switch estado {
        case "autorizada": .activo
        case "revocada", "caducada": .error
        case "desactivada", "fijada": .desconocido
        default: .aviso
        }
    }
}
