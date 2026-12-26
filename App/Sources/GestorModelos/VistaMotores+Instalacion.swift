//
//  VistaMotores+Instalacion.swift — propuesta, confirmación y job `motor
//  instalar`
//
//  La propuesta se muestra completa antes de pedir confirmación. El botón se
//  habilita solo si hay versión estable, origen oficial, hash, destino propio
//  y compilación limitada; una regresión de caché exige reconocimiento explícito.
//

import GestorModelosCore
import SwiftUI

/// Puerta de confirmación de una instalación o actualización de motor. Se extrae para
/// poder probarla sin montar la vista: una propuesta solo es confirmable si trae
/// versión, origen oficial, hash o commit, huella, destino propio y compilación
/// limitada; con una regresión de caché se exige reconocerla.
enum PuertaInstalacionMotor {
    /// Avisos que pueden bloquear esta instalación: solo los atribuidos al
    /// motor cuya propuesta se está confirmando. Un aviso de otro motor (o el
    /// que el servicio publica sin atribuir) se ve en Motores, pero no puede
    /// impedir una instalación que no tiene que ver con él.
    static func avisosAplicables(_ avisos: [AvisoCache], motor: String?) -> [AvisoCache] {
        guard let motor, !motor.isEmpty else { return [] }
        return avisos.filter { $0.motor == motor }
    }

    static func listo(_ propuesta: RespuestaInstalacionDetalle?,
                      avisos: [AvisoCache], autorizoRegresion: Bool) -> Bool {
        guard let p = propuesta, p.estado == "preparado",
              p.version != nil, p.origenOficial != nil,
              p.integridadEsperada != nil, p.confirmacion?.huella != nil,
              p.destino?.ruta != nil, p.destino?.stagingNvme == false,
              (p.compilacion?.maxJobs ?? 3) <= 2 else { return false }
        return avisos.isEmpty || autorizoRegresion
    }
}

struct InstalacionMotorVista: View {
    @Bindable var instalacion: AlmacenInstalacionMotor
    let avisos: [AvisoCache]
    @Environment(\.cerrarBrida) private var dismiss

    private var propuesta: RespuestaInstalacionDetalle? { instalacion.propuesta }
    /// Sin propuesta no se confirma nada: tampoco se pide reconocer una caché.
    private var avisosAplicables: [AvisoCache] {
        PuertaInstalacionMotor.avisosAplicables(avisos, motor: propuesta?.motor)
    }
    private var listoParaConfirmar: Bool {
        PuertaInstalacionMotor.listo(propuesta, avisos: avisosAplicables,
                                     autorizoRegresion: instalacion.autorizoRegresion)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.separacion) {
            cabecera
            ScrollView { detalle }.barrasEnMargenBrida()
            if !avisosAplicables.isEmpty {
                AvisoCacheVista(avisos: avisosAplicables)
                InterruptorBrida(TextosZona02d.t("motores.instalacion.he-revisado-regresion"), activo: $instalacion.autorizoRegresion)
            }
            if instalacion.job == nil, let veto = propuesta?.veto {
                ReglaBrida()
                LineaAvisoMotor(causa: veto.causa, version: propuesta?.version, motivo: veto.motivo, cves: veto.cves) {
                    EmptyView()
                }
            }
            acciones
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 480, idealWidth: 620, minHeight: 420, idealHeight: 640)
        // `contain`, no una etiqueta en el contenedor: con una etiqueta el
        // lector anunciaba «Instalación de motor» para Cancelar y Confirmar.
        .accessibilityElement(children: .contain)
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02d.t("motores.instalacion.titulo")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
            Text(propuesta.flatMap { $0.veto == nil ? nil : TextosVetoMotor.detalle(de: $0) }
                ?? TextosZona02d.t("motores.instalacion.detalle"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var detalle: some View {
        if instalacion.fase == .preparando {
            EstadoCargando(seccion: TextosZona02d.t("motores.instalacion.cargando-seccion"))
        } else if instalacion.faltanHerramientasApple {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                PiezaFaltanteVista(pieza: PiezaBase.herramientasApple)
                Button(TextosZona02d.t("piezas.continuar")) {
                    Task { await instalacion.preparar(instalacion.motorSolicitado ?? "") }
                }
                .buttonStyle(.bridaSecundario)
            }
        } else if let error = instalacion.errorTexto {
            EstadoSinDatos(titulo: TextosZona02d.t("motores.instalacion.error-preparar"), causa: error,
                           esError: true) {
                // Tras un fallo `propuesta` es nil: se reintenta el motor pedido.
                Task {
                    await instalacion.preparar(instalacion.motorSolicitado ?? propuesta?.motor ?? "",
                                               version: instalacion.versionSolicitada)
                }
            }
        } else if let p = propuesta {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02d.t("comun.motor"), PresentacionEvento.motorPresentado(p.motor) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                FilaClaveValor(TextosZona02d.t("plan-catalogo.version"), p.version ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
                if let bytes = p.bytesDeLaInstalacion {
                    FilaClaveValor(TextosZona02d.t(p.bytesInstalado == bytes ? "espacio.ocupara" : "motores.instalacion.descarga"),
                                   FormatoNumeros.bytes(bytes), anchoClave: 132)
                }
                FilaClaveValor(TextosZona02d.t("motores.vuelta-atras"), TextosZona02d.t(p.rollback.disponible ? "motores.instalacion.vuelve" : "motores.instalacion.no-vuelve"), anchoClave: 132)
                if let notas = p.textoNotasRelease, !notas.isEmpty {
                    NotasReleaseMotorVista(texto: notas)
                }
                DesplegableBrida(TextosZona02d.t("comun.detalles")) {
                    detalles(p).padding(.top, Estilo.espacioControl)
                }
                if let job = instalacion.job {
                    ProgresoInstalacionVista(job: job)
                    RegistroOperacionVista(resumen: ResumenOperacionMotor(job: job))
                }
            }
            .seleccionBrida()
        }
    }

    /// De dónde sale, cómo se comprueba y dónde queda: para quien quiera mirarlo antes de instalar.
    private func detalles(_ p: RespuestaInstalacionDetalle) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaClaveValor(TextosZona02d.t("motores.instalacion.origen-oficial"), p.origenOficial ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("plan-catalogo.destino"), p.destino?.ruta?.abreviandoCarpetaPersonal ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.instalacion.integridad"), p.integridadEsperada ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("plan-catalogo.confirmacion"), p.confirmacion?.huella ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("motores.instalacion.compilacion"),
                           TextosZona02d.t("motores.instalacion.compilacion-valor",
                                           p.compilacion?.makeflags ?? TextosZona02d.t("comun.sin-dato"),
                                           p.compilacion?.maxJobs.map(String.init) ?? TextosZona02d.t("comun.sin-dato")),
                           anchoClave: 132)
            if p.prueba?.turnoSeparado != false {
                FilaClaveValor(TextosZona02d.t("motores.instalacion.prueba"), TextosZona02d.t(p.prueba == nil ? "comun.sin-dato" : "motores.instalacion.turno-separado"), anchoClave: 132)
            }
            if let red = p.red {
                FilaClaveValor(TextosZona02d.t("motores.instalacion.red"),
                               "\(TextosZona02d.t(red.usa ? "comun.si" : "comun.no")) · \(red.proveedores.joined(separator: ", "))",
                               anchoClave: 132)
            }
        }
    }

    private var acciones: some View {
        HStack {
            Button(TextosZona02d.t("comun.cancelar")) {
                instalacion.detenerObservador()
                instalacion.cerrar()
                dismiss()
            }
            Spacer(minLength: Estilo.espacioControl)
            if let job = instalacion.job, job.cancelable {
                Button(instalacion.cancelando
                       ? TextosZona02d.t("motores.instalacion.cancelando")
                       : TextosZona02d.t("motores.instalacion.solicitar-cancelacion")) {
                    Task { await instalacion.cancelar() }
                }
                .disabled(instalacion.cancelando)
            }
            if instalacion.job == nil {
                let conVeto = propuesta?.veto != nil
                Button(conVeto ? TextosVetoMotor.usarIgualmente : TextosZona02d.t("motores.instalacion.confirmar")) {
                    Task { guard let huella = instalacion.propuesta?.confirmacion?.huella else { return }
                    await instalacion.confirmar(confirmacion: .trasClicExplicito(
                        accion: AccionFirmableBrida.motorInstalar.rawValue, huella: huella
                    ), usarIgualmente: conVeto) }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(!listoParaConfirmar || instalacion.fase != .preparado)
                .tooltipBrida(listoParaConfirmar ? TextosZona02d.t("motores.instalacion.tooltip-listo") : TextosZona02d.t("motores.instalacion.tooltip-faltan"))
                .deshabilitadaPorCondicion(.instalarMotor)
            } else {
                Button(instalacion.consultando
                       ? TextosZona02d.t("motores.instalacion.consultando")
                       : TextosZona02d.t("motores.instalacion.consultar-estado")) {
                    Task { await instalacion.consultar() }
                }
                .disabled(instalacion.consultando)
            }
        }
    }
}
