import GestorModelosCore
import SwiftUI

private enum ConfirmacionCambio {
    case mover, vacio, borrado
}

private enum ModoCambioTroncal: String, CaseIterable {
    case mover
    case vacio

    var titulo: String {
        switch self {
        case .mover: TextosZona02c.t("cambio.modo-mover")
        case .vacio: TextosZona02c.t("cambio.modo-vacio")
        }
    }
}

struct CambioAlmacenamientoHoja: View {
    @Bindable var modelo: AlmacenamientoAjustesModelo
    @Environment(\.cerrarBrida) private var cerrar
    @State private var volumenUUID = ""
    @State private var modo = ModoCambioTroncal.mover
    @State private var plan: PlanTroncal?
    @State private var avisoCambio: String?
    @State private var error: String?
    /// La confirmación va dentro de la hoja: un diálogo superpuesto la ocultaría y, al cerrarse,
    /// la hoja volvería sin el disco elegido ni el plan calculado.
    @State private var confirmacion: ConfirmacionCambio?
    /// La persona aceptó el aviso del disco interno para el disco que hay elegido ahora.
    @State private var aceptaDiscoInterno = false

    private var copiando: Bool { modelo.copia.enCurso }
    /// Los datos ya están en el disco elegido.
    private var migracionTerminada: Bool {
        guard case .copiada = modelo.copia.estado else { return false }
        return modelo.copia.copia?.plan.volumenUUID == volumenUUID
    }

    private var volumenSeleccionado: VolumenMontado? {
        modelo.volumenes.first { $0.uuid == volumenUUID }
    }

    private var opcionesVolumen: [(valor: String, titulo: String)] {
        modelo.volumenes
            .filter(modelo.configuracion.puedeSerTroncal)
            .map { ($0.uuid, TextosZona02c.t("cambio.opcion-volumen", $0.externo ? $0.nombre : TextosZona02c.t("almacenamiento.volumen-interno-sufijo", $0.nombre), FormatoNumeros.bytes($0.libreBytes))) }
    }

    /// El plan solo vale para el disco para el que se calculó.
    private var planVigente: PlanTroncal? {
        guard let plan, plan.volumenUUID == volumenUUID else { return nil }
        return plan
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            Text(TextosZona02c.t("cambio.elegir-disco"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)

            if opcionesVolumen.isEmpty {
                Text(TextosZona02c.t("cambio.sin-disco"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SelectorBrida(opciones: opcionesVolumen,
                              seleccion: Binding(get: { volumenUUID }, set: { nuevo in
                    guard nuevo != volumenUUID else { return }
                    // Un plan es de UN disco: al cambiar de disco se descarta y hay que calcularlo otra vez.
                    volumenUUID = nuevo
                    plan = nil
                    error = nil
                    confirmacion = nil
                    aceptaDiscoInterno = false
                }), etiquetaAccesible: TextosZona02c.t("cambio.disco-troncal"))
                .disabled(confirmacion != nil)
                if let volumen = volumenSeleccionado, !volumen.externo {
                    NotaEspacioPurgable(ruta: "/")
                    Text(AlmacenamientoAjustesModelo.avisoDiscoInterno)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SelectorBrida(opciones: ModoCambioTroncal.allCases.map { ($0.rawValue, $0.titulo) },
                              seleccion: Binding(get: { modo.rawValue }, set: {
                    if let nuevo = ModoCambioTroncal(rawValue: $0) { modo = nuevo; plan = nil; error = nil; confirmacion = nil }
                }), etiquetaAccesible: TextosZona02c.t("cambio.que-hacer"))
                .disabled(confirmacion != nil)

                if modo == .mover { contenidoPlan }
                else {
                    Text(TextosZona02c.t("cambio.empezar-aviso"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            CopiaDeAlmacenVista(copia: modelo.copia) { confirmacion = .borrado }

            if let error {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let avisoCambio {
                Text(avisoCambio).font(Estilo.ayuda).foregroundStyle(Estilo.estadoActivo)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let confirmacion {
                panelConfirmacion(confirmacion)
            } else {
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02c.t("comun.cerrar")) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                Spacer(minLength: 0)
                if modo == .mover {
                    Button(TextosZona02c.t("cambio.calcular-plan"), action: calcularPlan)
                        .buttonStyle(.bridaSecundario)
                        .disabled(volumenSeleccionado == nil || copiando)
                    Button(migracionTerminada ? TextosZona02c.t("cambio.cambiado") : TextosZona02c.t("cambio.modo-mover")) {
                        confirmacion = .mover
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(planVigente?.espacioSuficiente != true || copiando || migracionTerminada)
                } else {
                    Button(TextosZona02c.t("cambio.modo-vacio")) { confirmacion = .vacio }
                        .buttonStyle(.bridaPrimario)
                        .disabled(volumenSeleccionado == nil || copiando || avisoCambio != nil)
                }
            }
            }
        }
        .onAppear {
            volumenUUID = modelo.copia.copia?.plan.volumenUUID
                ?? modelo.configuracion.troncal?.uuid
                ?? opcionesVolumen.first?.valor
                ?? ""
        }
    }

    /// Mismas condiciones que tenían los botones de la hoja: el panel no deja confirmar un plan caducado.
    private func confirmarDeshabilitado(_ tipo: ConfirmacionCambio) -> Bool {
        switch tipo {
        case .mover: planVigente?.espacioSuficiente != true || copiando || migracionTerminada
        case .vacio: volumenSeleccionado == nil || copiando
        case .borrado: copiando
        }
    }

    @ViewBuilder
    private func panelConfirmacion(_ tipo: ConfirmacionCambio) -> some View {
        let (titulo, mensaje, accion, destructiva): (String, String, String, Bool) = switch tipo {
        case .mover: (TextosZona02c.t("cambio.confirmar-mover-titulo"), mensajeMover, TextosZona02c.t("cambio.modo-mover"), false)
        case .vacio: (TextosZona02c.t("cambio.confirmar-vacio-titulo"), mensajeEmpezarVacio, TextosZona02c.t("cambio.modo-vacio"), false)
        case .borrado: (TextosZona02c.t("cambio.confirmar-borrado-titulo"), AlmacenamientoAjustesModelo.mensajeBorrado(plan: modelo.copia.copia?.plan),
                         TextosZona02c.t("cambio.borrar-copia"), true)
        }
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Text(mensaje).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02c.t("comun.cancelar")) { confirmacion = nil }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                Button(accion) {
                    confirmacion = nil
                    switch tipo {
                    case .mover:
                        aceptaDiscoInterno = volumenSeleccionado?.externo == false
                        iniciarMigracion()
                    case .vacio: guardarTroncal()
                    case .borrado: Task { await modelo.copia.borrarOrigen() }
                    }
                }
                .buttonStyle(EstiloBotonBrida(tipo: destructiva ? .destructivo : .primario))
                .retornoConfirma(salvoSi: destructiva)
                .disabled(confirmarDeshabilitado(tipo))
            }
        }
    }

    /// Qué se va a hacer, con el disco, el tamaño y lo que no se podrá copiar. Se lee antes de confirmar.
    private var mensajeMover: String {
        guard let plan = planVigente else { return TextosZona02c.t("cambio.plan-caducado") }
        var texto = TextosZona02c.t("cambio.mover-intro", String(plan.totalElementos), FormatoNumeros.bytes(plan.totalBytes), plan.volumenNombre)
            + TextosZona02c.t("cambio.mover-aviso")
        for par in plan.pares {
            texto += "\n" + TextosZona02c.t("cambio.mover-par", par.etiqueta, par.origen.lastPathComponent, plan.volumenNombre)
        }
        if plan.totalOmitidos > 0 {
            texto += "\n" + TextosZona02c.t("cambio.mover-omitidos", String(plan.totalOmitidos))
        }
        if plan.destinoInterno { texto += "\n" + AlmacenamientoAjustesModelo.avisoDiscoInterno }
        return texto
    }

    private var mensajeEmpezarVacio: String {
        var texto = TextosZona02c.t("cambio.vacio-intro")
        if volumenSeleccionado?.externo == false { texto += "\n" + AlmacenamientoAjustesModelo.avisoDiscoInterno }
        return texto
    }

    @ViewBuilder
    private var contenidoPlan: some View {
        if let plan = planVigente {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02c.t("almacenamiento.disco"), plan.volumenNombre, anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("cambio.tamano"), FormatoNumeros.bytes(plan.totalBytes), anchoClave: 150)
                if plan.pares.count > 1 {
                    ForEach(plan.pares, id: \.contenido) { par in
                        FilaClaveValor(par.etiqueta, FormatoNumeros.bytes(par.plan.totalBytes), anchoClave: 150)
                    }
                }
                FilaClaveValor(TextosZona02c.t("cambio.tiempo-estimado"), TextosZona02c.t("cambio.tiempo-estimacion", Self.tiempo(plan.tiempoEstimadoSegundos)), anchoClave: 150)
                FilaClaveValor(TextosZona02c.t("almacenamiento.espacio-libre-etiqueta"), FormatoNumeros.bytes(plan.espacioLibreDestino), anchoClave: 150)
                if plan.pares.contains(where: { $0.contenido == .modelos }) {
                    Text(TextosZona02c.t("cambio.detener-motores"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if plan.totalOmitidos > 0 {
                    Text(TextosZona02c.t("cambio.omitidos-detalle", String(plan.totalOmitidos)))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if plan.espacioSuficiente {
                    Text(TextosZona02c.t("cambio.espacio-suficiente"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(TextosZona02c.t("cambio.sin-espacio"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if !copiando, !migracionTerminada {
            Text(TextosZona02c.t("cambio.calcular-para-ver"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func calcularPlan() {
        guard let volumen = volumenSeleccionado else { return }
        error = nil
        plan = nil
        guard volumen.uuid != modelo.configuracion.troncal?.uuid else {
            error = TextosZona02c.t("cambio.error-mismo-disco")
            return
        }
        do {
            plan = try modelo.planificarCambio(a: volumen)
            aceptaDiscoInterno = false
        } catch {
            self.error = AlmacenamientoAjustesModelo.mensaje(alPreparar: error)
        }
    }

    private func iniciarMigracion() {
        // Se usa el disco DEL PLAN. Si la selección cambió después de calcularlo, no se copia nada.
        guard !copiando, let plan, plan.espacioSuficiente else { return }
        guard plan.volumenUUID == volumenUUID else {
            error = TextosZona02c.t("cambio.error-plan-otro-disco")
            return
        }
        guard let volumen = modelo.volumenes.first(where: { $0.uuid == plan.volumenUUID }) else {
            error = AlmacenamientoAjustesModelo.mensaje(de: .volumenNoMontado)
            return
        }
        let aceptado = aceptaDiscoInterno
        Task { await modelo.copia.empezar(plan, a: volumen, aceptaDiscoInterno: aceptado) }
    }

    private func guardarTroncal() {
        guard let volumen = volumenSeleccionado else { return }
        do {
            try modelo.asignarTroncal(volumen, aceptaDiscoInterno: !volumen.externo)
            avisoCambio = Self.avisoCambioAplicado
        } catch let fallo as CambioTroncal.Error {
            error = AlmacenamientoAjustesModelo.mensaje(de: fallo)
        } catch {
            self.error = TextosZona02c.t("cambio.error-guardar-disco", error.localizedDescription)
        }
    }

    /// Los motores toman sus raíces de `raices.json` al arrancar. El vigilante ve el cambio y relanza, cuando
    /// descansan, los que ya estaban en marcha (`agentes_brida.py`).
    private static var avisoCambioAplicado: String {
        CambioTroncal.conexionPorDefecto == .activa
            ? TextosZona02c.t("cambio.aplicado-reiniciar")
            : TextosZona02c.t("cambio.aplicado")
    }

    static func tiempo(_ segundos: Double) -> String {
        if segundos < 60 { return TextosZona02c.t("cambio.tiempo-menos-minuto") }
        guard let enteros = Int(plazo: segundos, hasta: 100 * Int.plazoMaximo) else { return TextosZona02c.t("comun.sin-dato") }
        let minutos = (enteros + 59) / 60
        if minutos < 60 { return TextosZona02c.t("cambio.tiempo-minutos", String(minutos)) }
        let horas = minutos / 60
        let resto = minutos % 60
        return resto == 0 ? TextosZona02c.t("cambio.tiempo-horas", String(horas)) : TextosZona02c.t("cambio.tiempo-horas-min", String(horas), String(resto))
    }
}
