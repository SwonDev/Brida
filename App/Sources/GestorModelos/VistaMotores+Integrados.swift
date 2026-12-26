//
//  VistaMotores+Integrados.swift — motores descubiertos: de dónde salen, cómo se
//  verifican, activación con una confirmación y retirada limpia
//

import AppKit
import GestorModelosCore
import SwiftUI

struct PanelMotoresIntegrados: View {
    @State private var almacen = AlmacenMotoresIntegrados()
    @State private var porRetirar: MotorIntegrado?
    @State private var confirmando = false
    @State private var porActivar: MotorIntegrado?
    @State private var confirmandoActivacion = false

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("motores.integrados.titulo"),
                   detalle: TextosZona02d.t("motores.integrados.detalle")) {
            switch almacen.fase {
            case .cargando:
                EstadoCargando(seccion: TextosZona02d.t("motores.integrados.cargando-seccion"))
            case let .error(mensaje):
                EstadoSinDatos(titulo: TextosZona02d.t("motores.integrados.error"),
                               causa: mensaje, esError: true) {
                    Task { await almacen.cargar() }
                }
            case .listo:
                lista
            }
        }
        .task {
#if BRIDA_SIN_CAPTURAS
            await almacen.cargar()
#else
            let semilla = ArgumentosCaptura.novedades()
            if semilla == "carga" { return }   // captura del estado de carga: no se lee nada
            await almacen.cargar()
            SemillaCapturaNovedades.aplicarIntegrados(semilla, en: almacen)
            if semilla == "retirar" { pedirRetirada(almacen.motores.first { $0.estado == "integrado" }) }
            if semilla == "activar" { pedirActivacion(almacen.motores.first { $0.confirmacion != nil }) }
#endif
        }
        .dialogoBrida(TextosZona02d.t("comun.dos-partes", Self.rotuloRetirada(porRetirar),
                                      porRetirar?.nombre ?? TextosZona02d.t("motores.integrados.el-motor")),
                      isPresented: $confirmando, mensaje: Self.avisoRetirada(porRetirar),
                      confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("motores.integrados.confirmar-retirada", "\(Self.rotuloRetirada(porRetirar))"),
                                                    destructiva: true) {
                          guard let id = porRetirar?.id else { return }
                          Task { await almacen.retirar(id) }
                      })
        .dialogoBrida(TextosZona02d.t("motores.integrados.activar-titulo",
                                      porActivar?.nombre ?? TextosZona02d.t("motores.integrados.el-motor")),
                      isPresented: $confirmandoActivacion,
                      mensaje: Self.avisoActivacion(porActivar),
                      confirmar: AccionDialogoBrida(titulo: TextosZona02d.t("motores.integrados.activar-confirmar"), destructiva: false) {
                          guard let motor = porActivar, let huella = motor.confirmacion?.huella else { return }
                          let humana = ConfirmacionHumana.trasClicExplicito(
                              accion: AccionFirmableBrida.motorInstalar.rawValue, huella: huella)
                          Task { await almacen.activar(motor, confirmacion: humana) }
                      })
    }

    @ViewBuilder
    private var lista: some View {
        InterruptorBrida(TextosZona02d.t("motores.integrados.buscar-diario"), activo: Binding(
            get: { almacen.automatica },
            set: { activa in Task { await almacen.cambiarPolitica(automatica: activa) } }
        ))
        .disabled(almacen.ocupado)
        if let fallo = almacen.fallo {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if almacen.motores.isEmpty {
            Text(almacen.automatica
                 ? TextosZona02d.t("motores.integrados.vacio-auto")
                 : TextosZona02d.t("motores.integrados.vacio-manual"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(almacen.motores) { motor in
                    ReglaBrida()
                    FilaMotorIntegrado(motor: motor, ocupado: almacen.ocupado,
                                       activar: { pedirActivacion(motor) },
                                       retirar: { pedirRetirada(motor) })
                }
            }
        }
    }

    private func pedirRetirada(_ motor: MotorIntegrado?) {
        guard let motor else { return }
        porRetirar = motor
        confirmando = true
    }

    private func pedirActivacion(_ motor: MotorIntegrado?) {
        guard let motor, motor.confirmacion != nil else { return }
        porActivar = motor
        confirmandoActivacion = true
    }

    static func estado(_ motor: MotorIntegrado) -> (texto: String, tono: InsigniaBrida.Tono) {
        switch motor.estado {
        case "integrado": (TextosZona02d.t("motores.integrados.estado-integrado"), .activo)
        case "probando": (TextosZona02d.t("motores.integrados.estado-en-prueba"), .trabajando)
        case "propuesto": (motor.confirmacion == nil ? TextosZona02d.t("motores.integrados.estado-pendiente-prueba") : TextosZona02d.t("motores.integrados.estado-por-confirmar"), .desconocido)
        case "no_compatible": (TextosZona02d.t("motores.integrados.estado-no-compatible"), .bloqueado)
        case "cuarentena": (TextosZona02d.t("motores.integrados.estado-en-cuarentena"), .bloqueado)
        case "retirado": (TextosZona02d.t("motores.integrados.estado-retirado"), .desconocido)
        default: (motor.estado, .desconocido)
        }
    }

    /// Una propuesta aún no tiene archivos: se descarta; lo demás se retira.
    static func rotuloRetirada(_ motor: MotorIntegrado?) -> String {
        motor?.estado == "propuesto" ? TextosZona02d.t("estudio.recuperacion.descartar") : TextosZona02d.t("motores.integrados.retirar")
    }

    static func avisoRetirada(_ motor: MotorIntegrado?) -> String {
        motor?.estado == "propuesto"
            ? TextosZona02d.t("motores.integrados.aviso-descartar")
            : TextosZona02d.t("motores.integrados.aviso-retirar")
    }

    static func avisoActivacion(_ motor: MotorIntegrado?) -> String {
        let origen = [motor?.repo, motor?.version].compactMap { $0 }.joined(separator: " ")
        return TextosZona02d.t("motores.integrados.aviso-activar", "\(origen)")
    }

    /// La línea bajo la procedencia: qué respondió al probarlo, o por qué está como está.
    static func nota(_ motor: MotorIntegrado) -> String? {
        if motor.estado == "integrado" { return motor.prueba.map { TextosZona02d.t("motores.integrados.nota-prueba", "\($0)") } }
        if motor.confirmacion != nil {
            return TextosZona02d.t("motores.integrados.nota-confirmar")
        }
        guard let causa = motor.causa, !causa.isEmpty else { return nil }
        if motor.estado == "cuarentena" { return TextosZona02d.t("motores.integrados.nota-cuarentena", "\(causa)") }
        return causa.prefix(1).uppercased() + causa.dropFirst()
    }

    /// De dónde salió y con qué se verificó, en una sola línea que puede partirse.
    static func procedencia(_ motor: MotorIntegrado) -> String {
        var partes = [motor.repo, motor.licencia].compactMap { $0 }
        if let verificacion = motor.verificacion, let huella = motor.sha256, !huella.isEmpty {
            partes.append(TextosZona02d.t("motores.integrados.procedencia-verificacion", "\(verificacion)", "\(huella.prefix(12))"))
        }
        return partes.joined(separator: " · ")
    }

    /// El enlace viene del estado en disco: solo se abre si es HTTPS y de github.com.
    static func enlaceSeguro(_ texto: String?) -> URL? {
        guard let texto, let url = URL(string: texto),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com" else { return nil }
        return url
    }
}

private struct FilaMotorIntegrado: View {
    let motor: MotorIntegrado
    let ocupado: Bool
    let activar: () -> Void
    let retirar: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(motor.nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                        .lineLimit(1).truncationMode(.middle)
                        .tooltipBrida(motor.nombre)
                    if let version = motor.version {
                        Text(version).font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                            .lineLimit(1)
                            .tooltipBrida(TextosZona02d.t("motores.integrados.version", "\(version)"))
                    }
                    InsigniaBrida(PanelMotoresIntegrados.estado(motor).texto,
                                  tono: PanelMotoresIntegrados.estado(motor).tono)
                }
                Text(PanelMotoresIntegrados.procedencia(motor))
                    .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .tooltipBrida(motor.sha256.map { TextosZona02d.t("motores.integrados.sha-completo", "\($0)") })
                if let nota = PanelMotoresIntegrados.nota(motor) {
                    Text(nota).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let url = PanelMotoresIntegrados.enlaceSeguro(motor.enlace) {
                Button(TextosZona02d.t("motores.integrados.ver-repositorio")) { NSWorkspace.shared.open(url) }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02d.t("motores.integrados.abrir-repositorio", "\(motor.nombre)"))
            }
            if motor.retirable {
                Button(PanelMotoresIntegrados.rotuloRetirada(motor), action: retirar)
                    .buttonStyle(.bridaSecundario)
                    .disabled(ocupado)
                    .accessibilityLabel(TextosZona02d.t("comun.dos-partes", "\(PanelMotoresIntegrados.rotuloRetirada(motor))", "\(motor.nombre)"))
            }
            if motor.confirmacion != nil {
                Button(TextosZona02d.t("motores.integrados.activar"), action: activar)
                    .buttonStyle(.bridaPrimario)
                    .disabled(ocupado)
                    .accessibilityLabel(TextosZona02d.t("motores.integrados.activar-titulo", "\(motor.nombre)"))
            }
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .contain)
    }
}
