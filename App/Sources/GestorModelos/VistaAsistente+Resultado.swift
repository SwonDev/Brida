//
//  VistaAsistente+Resultado.swift — propuesta no confiable, guardia y plan
//
//  La transcripción es una lista de bloques separados por reglas de 1 pt. Cada
//  bloque conserva la procedencia del dato. La salida del modelo se etiqueta
//  como propuesta: nunca se presenta como compatibilidad verificada ni
//  habilita por sí sola una descarga.
//

import GestorModelosCore
import SwiftUI

struct AsistenteResultado: View {
    /// En la pestaña Diagnóstico la sección de sistema ya ocupa el vacío; no se
    /// repite «Sin análisis todavía» debajo.
    var muestraVacio = true
    @Environment(AlmacenApp.self) private var almacen
    @Environment(AlmacenDescargas.self) private var descargas
    @Environment(EstadoSecciones.self) private var estado

    private var asistente: EstadoAsistente { almacen.asistente }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            switch asistente.fase {
            case .inactivo:
                if let carga = cargaAutopiloto(asistente.faseAutopiloto) {
                    HStack(alignment: .center, spacing: Estilo.espacioControl) {
                        OrbesPensamiento(activo: true)
                        EstadoCargando(seccion: carga, forma: .lineas)
                    }
                } else if autopilotoTieneResultado {
                    // Diagnóstico escribe su resultado en `faseAutopiloto`, no en
                    // `fase`: sin esta rama el error o el plan quedaban invisibles
                    // bajo «Sin análisis todavía».
                    turnoUsuario
                    contenido
                } else if muestraVacio {
                    EstadoSinDatos(
                        titulo: TextosZona02c.t("asistente.sin-analisis"),
                        causa: TextosZona02c.t("asistente.sin-analisis-causa"),
                        esError: false
                    )
                }
            case .consultando, .proponiendo:
                turnoUsuario
                HStack(alignment: .center, spacing: Estilo.espacioControl) {
                    OrbesPensamiento(activo: true)
                    EstadoCargando(seccion: TextosZona02c.t("asistente.cargando-propuesta"), forma: TextosZona02c.formaCarga("asistente.cargando-propuesta"))
                }
            case let .error(mensaje):
                turnoUsuario
                EstadoSinDatos(titulo: TextosZona02c.t("asistente.error-analisis"), causa: mensaje,
                               esError: true) { Task { await almacen.consultarAsistente() } }
            case .listo:
                turnoUsuario
                contenido
            }
        }
    }

    /// Diagnóstico deja su desenlace en `faseAutopiloto`. Si ya terminó (o hay un
    /// trabajo en curso), el resultado se muestra en vez del estado vacío.
    private var autopilotoTieneResultado: Bool {
        hayDesenlaceAutopiloto(asistente.faseAutopiloto)
    }

    private var turnoUsuario: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02c.t("asistente.tu"))
            Text(asistente.entrada)
                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .seleccionBrida()
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var contenido: some View {
        if let mensaje = asistente.mensaje {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                Text(mensaje).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
        if let respuesta = asistente.respuesta { propuesta(respuesta) }
        if let guardia = asistente.guardia { guardiaBloque(guardia) }
        if let plan = asistente.plan { planBloque(plan) }
        if case let .error(mensaje) = asistente.faseAutopiloto {
            avisoAutopiloto(mensaje)
        }
        if let estado = asistente.estadoAutopiloto { estadoAutopilotoBloque(estado) }
        if let diagnostico = asistente.diagnostico { diagnosticoBloque(diagnostico) }
        if let plan = asistente.planAutopiloto { planAutopilotoBloque(plan) }
        if asistente.jobAutopiloto != nil { progresoBloque }
    }

    private func avisoAutopiloto(_ mensaje: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
            Text(ErrorLegible.legible(mensaje)).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func estadoAutopilotoBloque(_ estado: RespuestaEstadoAutopiloto) -> some View {
        bloque(TextosZona02c.t("asistente.estado-autopiloto")) {
            CampoAsistente(TextosZona02c.t("asistente.campo-capturado"), valor: estado.capturado.map { FormatoNumeros.fecha(texto: $0) } ?? "")
            CampoAsistente(TextosZona02c.t("asistente.campo-volumen"), valor: estado.volumenMontado.map { $0 ? TextosZona02c.t("asistente.montado") : TextosZona02c.t("asistente.no-montado") } ?? "")
            CampoAsistente(TextosZona02c.t("asistente.campo-planes"), valor: estado.planes.joined(separator: " · "))
            CampoAsistente(TextosZona02c.t("asistente.campo-trabajos"), valor: estado.trabajos.joined(separator: " · "))
            CampoAsistente(TextosZona02c.t("asistente.campo-intentos-fallidos"), valor: estado.intentosFallidos.joined(separator: " · "))
            if !estado.migracionesPendientes.isEmpty {
                CampoAsistente(TextosZona02c.t("asistente.campo-migraciones-pendientes"), valor: estado.migracionesPendientes
                    .map { TextosZona02c.t("asistente.migracion-fila", $0.tarea, PresentacionEvento.motorPresentado($0.motor) ?? $0.motor, $0.destino) }
                    .joined(separator: " · "))
            }
            if case let .fallo(codigo, mensaje) = estado.error {
                CampoAsistente(TextosZona02c.t("asistente.campo-error-servicio"), valor: TextosZona02c.t("asistente.error-servicio-valor", codigo, ErrorLegible.legible(mensaje)))
            }
        }
    }

    private func bloque<Contenido: View>(_ titulo: String, @ViewBuilder _ contenido: () -> Contenido) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            EtiquetaBrida(titulo).padding(.top, Estilo.espacioControl)
            contenido()
        }
    }

    private func propuesta(_ respuesta: RespuestaAsistencia) -> some View {
        bloque(TextosZona02c.t("asistente.propuesta-titulo")) {
            if let resumen = respuesta.resumen {
                Text(resumen).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                    .frame(maxWidth: 560, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosZona02c.t("asistente.resumen-propuesto-accesible", resumen))
            }
            CampoAsistente(TextosZona02c.t("asistente.campo-archivos"), valor: respuesta.propuesta.idsArchivos.joined(separator: ", "))
            CampoAsistente(TextosZona02c.t("asistente.campo-motivo"), valor: respuesta.propuesta.motivo)
            if !respuesta.propuesta.incertidumbres.isEmpty {
                CampoAsistente(TextosZona02c.t("asistente.campo-dudas"), valor: respuesta.propuesta.incertidumbres.joined(separator: " · "))
            }
            let evidencias = respuesta.evidencias.map(\.fuente).joined(separator: ", ")
            if !evidencias.isEmpty { CampoAsistente(TextosZona02c.t("asistente.campo-fuentes"), valor: evidencias) }
            Text(TextosZona02c.t("asistente.salida-modelo-aviso"))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func guardiaBloque(_ guardia: RespuestaPreverMemoria) -> some View {
        bloque(TextosZona02c.t("asistente.antes-de-cargar")) {
            CampoAsistente(TextosZona02c.t("asistente.campo-modelo"), valor: guardia.modelo ?? "")
            CampoAsistente(TextosZona02c.t("asistente.campo-motor"), valor: guardia.motor ?? "")
            if let reservada = guardia.wiredGib, let techo = guardia.techoWiredGib {
                CampoAsistente(TextosZona02c.t("asistente.campo-memoria"), valor: TextosZona02c.t("asistente.memoria-reservada", FormatoNumeros.gib(reservada), FormatoNumeros.gib(techo)))
            }
            ForEach(guardia.evaluaciones, id: \.contexto) { evaluacion in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    Text(FormatoNumeros.contexto(evaluacion.contexto))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                        .frame(width: Estilo.anchoClaveCorta, alignment: .leading)
                    Text(evaluacion.veredicto ?? TextosZona02c.t("comun.sin-dato"))
                        .font(Estilo.mono(12))
                        .foregroundStyle(evaluacion.puedeCargar == true ? Estilo.estadoActivo : Estilo.estadoError)
                    if let motivo = evaluacion.motivo, !motivo.isEmpty {
                        Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
            if let bloqueo = guardia.arranqueBloqueado, bloqueo.bloqueado == true,
               let motivo = bloqueo.motivo {
                Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let fuente = guardia.fuente {
                Text(fuente).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    private func planBloque(_ plan: RespuestaPlan) -> some View {
        bloque(TextosZona02c.t("asistente.plan-preparado")) {
            CampoAsistente(TextosZona02c.t("asistente.campo-archivos"), valor: plan.archivos.map(\.nombre).joined(separator: ", "))
            let cuantizacion = plan.archivos.compactMap(\.cuantizacion).joined(separator: ", ")
            if !cuantizacion.isEmpty { CampoAsistente(TextosZona02c.t("asistente.campo-cuantizacion"), valor: cuantizacion) }
            CampoAsistente(TextosZona02c.t("asistente.campo-motor"), valor: plan.motor.id ?? "")
            CampoAsistente(TextosZona02c.t("asistente.campo-espacio"), valor: plan.destino.bytesNecesarios.map { PresentacionCatalogo.tamano($0) } ?? "")
            DesplegableBrida(TextosZona02c.t("asistente.procedencia")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    CampoAsistente(TextosZona02c.t("asistente.campo-carpeta"), valor: plan.destino.ruta ?? "")
                    CampoAsistente(TextosZona02c.t("asistente.campo-pasos"), valor: plan.pasos.map { PalabrasServicio.texto($0.id.rawValue) }.joined(separator: " → "))
                }
                .padding(.top, Estilo.espacioControl)
            }
            Text(TextosZona02c.t("asistente.solo-plan"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            if plan.planId != nil {
                Button(TextosZona02c.t("asistente.crear-plan-descargas")) {
                    let entrada = AlmacenDescargas.entrada(desde: plan)
                    descargas.registrarPlan(plan, entrada: entrada, titulo: plan.entrada.valor ?? TextosZona02c.t("asistente.modelo-propuesto"))
                    if let destino = Seccion.todasPorId["descargas"] { estado.seleccionar(destino) }
                }
                .buttonStyle(.bridaPrimario)
                .accessibilityLabel(TextosZona02c.t("asistente.registrar-plan-accesible"))
            }
        }
    }

    // MARK: - Autopiloto

    private func diagnosticoBloque(_ diagnostico: RespuestaDiagnosticoAutopiloto) -> some View {
        bloque(TextosZona02c.t("asistente.diagnostico-autopiloto")) {
            CampoAsistente(TextosZona02c.t("asistente.campo-estado"), valor: PalabrasServicio.texto(diagnostico.estado))
            CampoAsistente(TextosZona02c.t("asistente.campo-objetivo"), valor: diagnostico.objetivo.map { TextosZona02c.t("asistente.tipo-id", $0.tipo, $0.id) } ?? "")
            CampoAsistente(TextosZona02c.t("asistente.campo-causa"), valor: diagnostico.causa.map { TextosZona02c.t("asistente.codigo-resumen", $0.codigo, $0.resumen) } ?? "")
            if !diagnostico.evidencias.isEmpty {
                DesplegableBrida(TextosZona02c.t("asistente.evidencia")) {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        ForEach(Array(diagnostico.evidencias.enumerated()), id: \.offset) { _, evidencia in
                            Text(TextosZona02c.t("asistente.evidencia-fila", evidencia.fuente, evidencia.esperado ?? TextosZona02c.t("comun.sin-dato"), evidencia.observado ?? TextosZona02c.t("comun.sin-dato")))
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, Estilo.espacioControl)
                }
            }
            CampoAsistente(TextosZona02c.t("asistente.campo-reparable"), valor: diagnostico.reparable ? TextosZona02c.t("asistente.reparable-si") : TextosZona02c.t("asistente.no"))
            if diagnostico.requiereRed {
                Text(TextosZona02c.t("asistente.reparacion-red"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            if !diagnostico.reparable {
                Text(TextosZona02c.t("asistente.sin-reparacion"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else if let objetivo = diagnostico.objetivo, let causa = diagnostico.causa {
                Button(TextosZona02c.t("asistente.preparar-reparacion")) {
                    Task { await almacen.repararAutopiloto(objetivo, causaId: causa.codigo) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.asistente.faseAutopiloto.trabajando)
                .accessibilityLabel(TextosZona02c.t("asistente.preparar-reparacion-accesible"))
            }
        }
    }

    private func planAutopilotoBloque(_ plan: PlanAutopiloto) -> some View {
        bloque(TextosZona02c.t("asistente.plan-autopiloto")) {
            // Una licencia por aceptar tiene nombre propio y acciones; no se queda en «bloqueado».
            let aceptacion = plan.bloqueos.first(where: ModeloAceptacionLicencia.esAceptacion)
            CampoAsistente(TextosZona02c.t("asistente.campo-estado"), valor: aceptacion == nil ? PalabrasServicio.texto(plan.estado) : TextosZona02c.t("asistente.requiere-licencia"))
            if let bloqueo = aceptacion {
                AceptacionLicenciaMotorVista(plan: plan, bloqueo: bloqueo)
            }
            CampoAsistente(TextosZona02c.t("asistente.campo-plan"), valor: PalabrasServicio.texto(plan.estado))
            CampoAsistente(TextosZona02c.t("asistente.campo-huella"), valor: plan.huella.map { String($0.prefix(20)) + "…" } ?? "")
            CampoAsistente(TextosZona02c.t("asistente.campo-objetivo"), valor: plan.objetivo.map { TextosZona02c.t("asistente.tipo-id", $0.tipo, $0.id) } ?? "")
            if !plan.elementos.isEmpty {
                EtiquetaBrida(TextosZona02c.t("asistente.grafo-procedencia"))
                ForEach(plan.elementos) { elemento in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PalabrasServicio.texto(elemento.tipo))
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                        Text([elemento.origen?.proveedor, elemento.origen?.repo,
                              elemento.origen?.revision, elemento.origen?.archivo]
                             .compactMap { $0 }.joined(separator: " · "))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        Text(TextosZona02c.t("asistente.destino-fila", elemento.destino ?? TextosZona02c.t("comun.sin-dato"), elemento.bytesDescarga.map { FormatoNumeros.bytes($0) } ?? TextosZona02c.t("asistente.bytes-sin-dato"), elemento.estimado ? TextosZona02c.t("asistente.estimado") : ""))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            }
            if !plan.dependencias.isEmpty {
                CampoAsistente(TextosZona02c.t("asistente.campo-dependencias"), valor: plan.dependencias
                    .map { TextosZona02c.t("asistente.dependencia-fila", $0.de, $0.relacion, $0.a) }.joined(separator: " · "))
            }
            if !plan.pasos.isEmpty {
                CampoAsistente(TextosZona02c.t("asistente.campo-pasos"), valor: plan.pasos
                    .sorted { $0.orden < $1.orden }
                    .map { TextosZona02c.t("asistente.paso-fila", String($0.orden), $0.accion, $0.via ?? TextosZona02c.t("asistente.sin-via"), $0.elemento ?? TextosZona02c.t("asistente.sin-elemento")) }
                    .joined(separator: " · "))
            }
            CampoAsistente(TextosZona02c.t("asistente.campo-bytes"), valor: plan.bytes.map { b in
                TextosZona02c.t("asistente.bytes-detalle", b.descarga.map { FormatoNumeros.bytes($0) } ?? TextosZona02c.t("comun.sin-dato"), b.instalacion.map { FormatoNumeros.bytes($0) } ?? TextosZona02c.t("comun.sin-dato"), b.reserva.map { FormatoNumeros.bytes($0) } ?? TextosZona02c.t("comun.sin-dato"))
            } ?? "")
            if !plan.efectos.isEmpty { CampoAsistente(TextosZona02c.t("asistente.campo-efectos"), valor: plan.efectos.joined(separator: " · ")) }
            if !plan.precondiciones.isEmpty {
                CampoAsistente(TextosZona02c.t("asistente.campo-precondiciones"), valor: plan.precondiciones
                    .map { TextosZona02c.t("asistente.precondicion-fila", $0.codigo, $0.cumple ? TextosZona02c.t("asistente.si") : TextosZona02c.t("asistente.no"), $0.detalle.map { TextosZona02c.t("asistente.detalle-sufijo", $0) } ?? "") }
                    .joined(separator: " · "))
            }
            if !plan.bloqueos.isEmpty {
                CampoAsistente(TextosZona02c.t("asistente.campo-bloqueos"), valor: plan.bloqueos
                    .map { TextosZona02c.t("asistente.bloqueo-fila", $0.codigo, $0.elemento ?? "", $0.detalle ?? "") }
                    .joined(separator: " · "))
            }
            CampoAsistente(TextosZona02c.t("asistente.campo-reversible"), valor: plan.reversible ? TextosZona02c.t("asistente.reversible-si") : TextosZona02c.t("asistente.no"))
            Text(TextosZona02c.t("asistente.solo-preparado"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)

            InterruptorBrida(TextosZona02c.t("asistente.revisado"), activo: Binding(
                get: { almacen.asistente.confirmacionPlan },
                set: { almacen.asistente.confirmacionPlan = $0 }
            ))
            .disabled(!plan.esAplicable)
            Button(TextosZona02c.t("asistente.aplicar-plan")) {
                guard let huella = plan.huella else { return }
                Task { await almacen.aplicarPlanAutopiloto(confirmacion: .trasClicExplicito(
                    accion: AccionFirmableBrida.autopilotoEjecutar.rawValue, huella: huella
                )) }
            }
            .buttonStyle(.bridaPrimario)
            .disabled(!plan.esAplicable || !almacen.asistente.confirmacionPlan)
            .accessibilityLabel(TextosZona02c.t("asistente.aplicar-plan-accesible"))
        }
    }

    @ViewBuilder
    private var progresoBloque: some View {
        bloque(TextosZona02c.t("asistente.trabajo-autopiloto")) {
            CampoAsistente(TextosZona02c.t("asistente.campo-trabajo"), valor: almacen.asistente.jobAutopiloto ?? "")
            if let progreso = almacen.asistente.progresoAutopiloto {
                CampoAsistente(TextosZona02c.t("asistente.campo-estado"), valor: PalabrasServicio.texto(progreso.estado.rawValue))
                if let avance = progreso.progreso, let total = avance.total, total > 0,
                   let hechos = avance.hechos {
                    CampoAsistente(TextosZona02c.t("trabajo.progreso"), valor: TextosZona02c.t("asistente.progreso-fila", String(hechos), String(total), PalabrasServicio.unidad(avance.unidad ?? "")))
                } else {
                    CampoAsistente(TextosZona02c.t("trabajo.progreso"), valor: TextosZona02c.t("asistente.sin-porcentaje"))
                }
                Button(TextosZona02c.t("asistente.consultar-estado")) {
                    Task { await almacen.consultarProgresoAutopiloto() }
                }
                .buttonStyle(.bridaSecundario)
            } else {
                Text(TextosZona02c.t("asistente.estado-no-leido"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                Button(TextosZona02c.t("asistente.consultar-estado")) {
                    Task { await almacen.consultarProgresoAutopiloto() }
                }
                .buttonStyle(.bridaSecundario)
            }
            if let plan = almacen.asistente.planAutopiloto, plan.reversible,
               let objetivo = plan.objetivo {
                Button(TextosZona02c.t("asistente.preparar-deshacer")) {
                    Task { await almacen.repararAutopiloto(objetivo, causaId: "rollback") }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.asistente.faseAutopiloto.trabajando)
                .accessibilityLabel(TextosZona02c.t("asistente.preparar-deshacer-accesible"))
            }
            Button(TextosZona02c.t("asistente.descartar-plan")) {
                Task { await almacen.descartarPlanAutopiloto() }
            }
            .buttonStyle(.bridaSecundario)
        }
    }
}

/// Diagnóstico escribe su desenlace en `faseAutopiloto` y no toca `fase`: la
/// vista debe enseñarlo cuando ya terminó (o hay un trabajo en curso). Pura.
func hayDesenlaceAutopiloto(_ fase: EstadoAsistente.FaseAutopiloto) -> Bool {
    switch fase {
    case .listo, .enCurso, .error: return true
    case .inactivo, .diagnosticando, .preparando, .aplicando: return false
    }
}

/// Sección que se está cargando cuando el Autopiloto trabaja sin una fase
/// `asistir`: el resultado debe decirlo en vez de quedarse en «Sin análisis
/// todavía» con el botón desactivado. Pura para probarla sin ventanas.
func cargaAutopiloto(_ fase: EstadoAsistente.FaseAutopiloto) -> String? {
    switch fase {
    case .diagnosticando: return TextosZona02c.t("asistente.cargando-diagnostico")
    case .preparando: return TextosZona02c.t("asistente.cargando-plan")
    case .aplicando: return TextosZona02c.t("asistente.cargando-aplicacion")
    case .inactivo, .listo, .enCurso, .error: return nil
    }
}

/// Par clave–valor del asistente: un valor vacío se dice «Sin dato».
private struct CampoAsistente: View {
    let titulo: String
    let valor: String

    init(_ titulo: String, valor: String) {
        self.titulo = titulo
        self.valor = valor
    }

    var body: some View {
        FilaClaveValor(titulo, valor.isEmpty ? TextosZona02c.t("comun.sin-dato") : valor, anchoClave: 104)
            .seleccionBrida()
    }
}
