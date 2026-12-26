//
//  VistaVetoMotor.swift — por qué Brida frena una versión y cómo usarla igualmente
//
//  La ficha explica cada freno con su causa y su riesgo, y ofrece usar esa versión o deshacer esa decisión. La hoja
//  de instalación repite el mismo aviso junto al botón que lo acepta.
//

import GestorModelosCore
import SwiftUI

/// Lo que la ficha puede pedir sobre un freno. Lo resuelve la sección Motores.
struct AccionesVetoMotor {
    var deshaciendo: DecisionMotor?
    var error: (decision: DecisionMotor, causa: String)?
    /// Abre la propuesta del motor; sin versión, la que Brida instalaría.
    var proponer: (_ motor: String, _ version: String?) -> Void = { _, _ in }
    var deshacer: (DecisionMotor) -> Void = { _ in }
}

enum TextosVetoMotor {
    static var usarIgualmente: String {
        TextosBrida.texto("motores.veto.usar", respaldo: "Usar igualmente")
    }

    static var detalleHoja: String {
        TextosBrida.texto("motores.veto.hoja.detalle", respaldo: "La propuesta no cambia nada. Si eliges usarla, Brida la prueba y la usará aunque la prueba falle; el resultado te lo dirá y puedes deshacerlo en la ficha del motor.")
    }

    /// Una versión que ya está en el disco se activa sin volver a probarla.
    static var detalleHojaSinPrueba: String {
        TextosBrida.texto("motores.veto.hoja.sin-prueba", respaldo: "Esta versión ya está descargada. Si eliges usarla, Brida la activa tal cual, sin probarla antes. Puedes deshacerlo en la ficha del motor.")
    }

    static func detalle(de propuesta: RespuestaInstalacionDetalle) -> String {
        propuesta.prueba?.turnoSeparado == false ? detalleHojaSinPrueba : detalleHoja
    }

    static func titulo(_ causa: CausaVetoMotor, version: String?) -> String {
        let version = version ?? "?"
        return switch causa {
        case .bloqueo:
            TextosBrida.texto("motores.veto.titulo.bloqueo", respaldo: "Motor frenado por un fallo conocido")
        case .cve:
            TextosBrida.texto("motores.veto.titulo.cve", respaldo: "La versión %@ tiene avisos de seguridad",
                              causa: version)
        case .version:
            TextosBrida.texto("motores.veto.titulo.version", respaldo: "La versión %@ no superó su prueba",
                              causa: version)
        case .persona:
            TextosBrida.texto("motores.veto.titulo.persona", respaldo: "Retiraste la versión %@", causa: version)
        case .entorno:
            TextosBrida.texto("motores.veto.titulo.entorno",
                              respaldo: "La versión %@ no pudo probarse en este Mac", causa: version)
        case .desconocida:
            TextosBrida.texto("motores.veto.titulo.desconocida",
                              respaldo: "La versión %@ está frenada sin causa anotada", causa: version)
        case .ilegible:
            TextosBrida.texto("motores.veto.titulo.ilegible",
                              respaldo: "No se puede comprobar qué versiones tienen fallos conocidos")
        }
    }

    static func riesgo(_ causa: CausaVetoMotor) -> String {
        switch causa {
        case .bloqueo:
            TextosBrida.texto("motores.veto.riesgo.bloqueo",
                              respaldo: "Si lo usas puede fallar, cerrar otras tareas o reiniciar el Mac.")
        case .cve:
            TextosBrida.texto("motores.veto.riesgo.cve", respaldo: "Sus vulnerabilidades son públicas: un archivo o una petición preparados para ello podrían aprovecharlas.")
        case .version:
            TextosBrida.texto("motores.veto.riesgo.version", respaldo: "Falló al probarla en este Mac. Puede no arrancar o cerrarse mientras trabaja.")
        case .persona:
            TextosBrida.texto("motores.veto.riesgo.persona", respaldo: "Volviste a la versión anterior. Puede repetir el problema que te llevó a quitarla.")
        case .entorno:
            TextosBrida.texto("motores.veto.riesgo.entorno", respaldo: "La prueba se interrumpió por algo de este Mac, no por la versión. Puede funcionar o no arrancar.")
        case .desconocida:
            TextosBrida.texto("motores.veto.riesgo.desconocida", respaldo: "No se guardó el motivo. Puede fallar al arrancar o mientras trabaja.")
        case .ilegible:
            TextosBrida.texto("motores.veto.riesgo.ilegible", respaldo: "La lista de versiones con fallos falta o está dañada. Brida no cambiará sola de motor hasta recuperarla, y la versión que elijas podría fallar.")
        }
    }
}

/// Icono, título, explicación y detalle, con la acción debajo.
struct LineaAvisoMotor<Accion: View>: View {
    let icono: IconoBrida
    let titulo: String
    var texto: String?
    var detalle: String?
    @ViewBuilder var accion: Accion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(icono)
                .foregroundStyle(Estilo.estadoTrabajando)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    if let texto { Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo) }
                    if let detalle {
                        Text(detalle).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading)
                .accessibilityElement(children: .combine)
                accion
            }
            Spacer(minLength: 0)
        }
    }
}

extension LineaAvisoMotor {
    /// Un freno con su causa, su riesgo y lo que el registro anotó.
    init(causa: CausaVetoMotor, version: String?, motivo: String?, cves: [String], @ViewBuilder accion: () -> Accion) {
        let detalle = [motivo.map(TextoLegible.limpiar), cves.joined(separator: ", ")]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n")
        self.init(icono: causa == .bloqueo ? .bloqueado : .aviso,
                  titulo: TextosVetoMotor.titulo(causa, version: version), texto: TextosVetoMotor.riesgo(causa),
                  detalle: detalle.isEmpty ? nil : detalle, accion: accion)
    }
}

extension LineaAvisoMotor where Accion == EmptyView {
    init(icono: IconoBrida, titulo: String, texto: String? = nil, detalle: String? = nil) {
        self.init(icono: icono, titulo: titulo, texto: texto, detalle: detalle) { EmptyView() }
    }
}

/// Pin, frenos, decisiones y avisos de seguridad de un motor en su ficha. Sin nada que contar no ocupa sitio.
struct FrenosMotorVista: View {
    let fila: FilaMotor
    let acciones: AccionesVetoMotor

    var body: some View {
        if fila.versionPropia || !fila.frenos.isEmpty || !fila.avisosSeguridad.isEmpty || fila.versionSegura != nil
            || fila.motivoFijacion != nil || !fila.modelosEnVersionAnterior.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                if fila.versionPropia { versionPropia }
                if let motivo = fila.motivoFijacion {
                    LineaAvisoMotor(icono: .informacion,
                                    titulo: TextosBrida.texto("motores.fijado.titulo",
                                                              respaldo: "Este motor no se actualiza solo"),
                                    texto: motivo)
                }
                if !fila.modelosEnVersionAnterior.isEmpty {
                    LineaAvisoMotor(icono: .informacion,
                                    titulo: TextosBrida.texto(
                                        "motores.anterior.titulo",
                                        respaldo: "Hay modelos que siguen con la compilación anterior"),
                                    texto: TextosBrida.texto("motores.anterior.texto", respaldo: "%@. Conservan la compilación con la que ya funcionaban; las versiones nuevas no la cambian ni la borran.",
                                                             causa: fila.modelosEnVersionAnterior.joined(separator: ", ")))
                }
                if let segura = fila.versionSegura { versionSegura(segura) }
                ForEach(Array(fila.frenos.enumerated()), id: \.offset) { _, freno in
                    if freno.decidida, let version = freno.version {
                        decidida(freno, DecisionMotor(motor: fila.id, version: version))
                    } else {
                        enPie(freno)
                    }
                }
                if !fila.avisosSeguridad.isEmpty {
                    LineaAvisoMotor(icono: .aviso,
                                    titulo: TextosBrida.texto("motores.veto.avisos.titulo",
                                                              respaldo: "Avisos de seguridad de la versión instalada"),
                                    detalle: fila.avisosSeguridad.joined(separator: "\n\n"))
                }
            }
            .padding(.vertical, Estilo.espacioControl)
        }
    }

    private var versionPropia: some View {
        LineaAvisoMotor(icono: .informacion,
                        titulo: TextosBrida.texto("motores.propia.titulo", respaldo: "Esta versión la pusiste tú"),
                        texto: TextosBrida.texto(
                            "motores.propia.texto",
                            respaldo: "Brida no la actualiza ni la cambia. Si pasas a la de Brida, la tuya no se borra.")) {
            if fila.instalable == true {
                Button(TextosBrida.texto("motores.propia.accion", respaldo: "Usar la de Brida…")) {
                    acciones.proponer(fila.id, nil)
                }
                .buttonStyle(.bridaSecundario)
                .deshabilitadaPorCondicion(.instalarMotor)
            }
        }
    }

    private func versionSegura(_ version: String) -> some View {
        LineaAvisoMotor(icono: .informacion,
                        titulo: TextosBrida.texto("motores.veto.segura.titulo",
                                                  respaldo: "Ya hay una versión sin fallos conocidos: %@",
                                                  causa: version)) {
            Button(TextosBrida.texto("motores.veto.segura.accion", respaldo: "Ver propuesta")) {
                acciones.proponer(fila.id, version)
            }
            .buttonStyle(.bridaSecundario)
            .deshabilitadaPorCondicion(.instalarMotor)
        }
    }

    private func enPie(_ freno: FrenoMotor) -> some View {
        LineaAvisoMotor(causa: freno.causa, version: freno.version, motivo: freno.motivo, cves: freno.cves) {
            if freno.ofrecible {
                Button(TextosVetoMotor.usarIgualmente + "…") { acciones.proponer(fila.id, freno.version) }
                    .buttonStyle(.bridaSecundario)
                    .deshabilitadaPorCondicion(.instalarMotor)
                    .tooltipBrida(TextosBrida.texto("motores.veto.usar.ayuda",
                                                    respaldo: "Enseña la propuesta con su riesgo; todavía no instala nada"))
                    .accessibilityLabel(TextosBrida.texto(
                        "motores.veto.usar.accesible", respaldo: "Usar igualmente %@",
                        causa: [NombreModelo.presentable(fila.id), freno.version].compactMap(\.self)
                            .joined(separator: " ")))
            }
        }
    }

    private func decidida(_ freno: FrenoMotor, _ decision: DecisionMotor) -> some View {
        LineaAvisoMotor(
            icono: .aviso,
            titulo: TextosBrida.texto("motores.veto.decidida.titulo", respaldo: "Decidiste usar la versión %@",
                                      causa: decision.version),
            texto: TextosVetoMotor.riesgo(freno.causa) + "\n" + TextosBrida.texto("motores.veto.decidida.ayuda", respaldo: "Brida no la cambiará sola. Si lo deshaces, vuelve la última versión sin fallos conocidos que haya en este Mac; si no hay ninguna, el motor deja de usarse."),
            detalle: freno.cves.isEmpty ? nil : freno.cves.joined(separator: ", ")
        ) {
            let enCurso = acciones.deshaciendo == decision
            Button(enCurso ? TextosBrida.texto("motores.veto.deshaciendo", respaldo: "Deshaciendo…")
                           : TextosBrida.texto("motores.veto.deshacer", respaldo: "Deshacer")) {
                acciones.deshacer(decision)
            }
            .buttonStyle(.bridaSecundario)
            .disabled(acciones.deshaciendo != nil)
            .accessibilityLabel(TextosBrida.texto("motores.veto.deshacer.accesible",
                                                  respaldo: "Deshacer la decisión de usar la versión %@",
                                                  causa: decision.version))
            if let error = acciones.error, error.decision == decision {
                Text(TextosBrida.texto("motores.veto.deshacer.error", respaldo: "No se pudo deshacer: %@",
                                       causa: error.causa))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
