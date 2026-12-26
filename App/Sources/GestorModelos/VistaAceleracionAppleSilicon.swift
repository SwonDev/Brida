//
//  VistaAceleracionAppleSilicon.swift — fila e interruptor en Motores › ComfyUI
//
//  El interruptor no instala al pintarse: prepara, muestra versión, licencia, red,
//  dependencias fijadas y respaldo, y solo el botón de confirmación ejecuta con la
//  huella. Nace apagado y dice con honestidad cuánto aporta: ganancia marginal en
//  imagen y vídeo más lento. Los modos aproximados del paquete se muestran apagados.
//

import GestorModelosCore
import SwiftUI

struct VistaAceleracionAppleSilicon: View {
    @State private var almacen = AlmacenAceleracionAppleSilicon()
    @State private var mostrarLicencia = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02c.t("aceleracion.titulo"))
                Spacer(minLength: 0)
                if let estado = almacen.estado {
                    InsigniaBrida(estado.estado.titulo, tono: tono(estado))
                        .accessibilityIdentifier("aceleracion-estado")
                }
            }
            interruptor
            if let estado = almacen.estado {
                detalle(estado)
            } else {
                contenidoSinEstado
            }
            if let preparacion = almacen.preparacion {
                confirmacion(preparacion)
            }
            if let aviso = almacen.aviso {
                Text(aviso)
                    .font(Estilo.ayuda)
                    .foregroundStyle(almacen.avisoEsError ? Estilo.estadoError : Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("aceleracion-aviso")
            }
        }
        .padding(.vertical, Estilo.espacioGrupo)
        .task { await almacen.cargar() }
        .hojaBrida(isPresented: $mostrarLicencia, titulo: TextosZona02c.t("aceleracion.licencia-titulo")) {
            LicenciaAceleracionAppleSiliconVista(estado: almacen.estado)
        }
    }

    private var interruptor: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            InterruptorBrida(almacen.etiquetaInterruptor, activo: Binding(
                get: { almacen.estaActiva },
                set: { _ in Task { await almacen.alternar() } }))
            .disabled(!almacen.puedeAlternar)
            .accessibilityLabel(TextosZona02c.t("aceleracion.titulo"))
            .accessibilityValue(almacen.textoEstado)
            .accessibilityIdentifier("aceleracion-interruptor")
            if let progreso = almacen.textoProgreso {
                Text(progreso)
                    .font(Estilo.fuente(.valor))
                    .foregroundStyle(Estilo.textoSecundario)
                    .accessibilityIdentifier("aceleracion-progreso")
            }
            Spacer(minLength: 0)
            if let resumen = almacen.textoResumen {
                Text(resumen)
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
                    .tooltipBrida(TextosZona02c.t("aceleracion.tooltip-commit"))
            }
        }
    }

    @ViewBuilder
    private func detalle(_ estado: AceleracionAppleSilicon) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if let aviso = estado.aviso {
                Text(aviso)
                    .font(Estilo.ayuda)
                    .foregroundStyle(estado.esCompatible ? Estilo.textoSecundario : Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                dato(TextosZona02c.t("aceleracion.campo-chip"), estado.chip)
                dato(TextosZona02c.t("aceleracion.campo-macos"), estado.macos)
                dato(TextosZona02c.t("aceleracion.campo-version"), estado.textoVersion)
                Button(TextosZona02c.t("aceleracion.licencia-boton", estado.licencia)) { mostrarLicencia = true }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02c.t("aceleracion.ver-licencia", estado.licencia))
            }
            if let rendimiento = estado.rendimiento {
                Text(rendimiento)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("aceleracion-rendimiento")
            }
            Text(estado.perfilDetalle ?? TextosZona02c.t("aceleracion.perfil-apagado"))
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("aceleracion-perfil")
            if let aviso = estado.modosAproximados.avisoInt8 {
                Text(TextosZona02c.t("aceleracion.aviso-opcion-aparte", aviso))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("aceleracion-aviso-int8")
            }
            if let dependencias = estado.dependencias, !dependencias.isEmpty {
                Text(TextosZona02c.t("aceleracion.dependencias-fijadas", dependencias.map(\.texto).joined(separator: ", ")))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if estado.instalada, let respaldo = estado.respaldo {
                Text(TextosZona02c.t("aceleracion.respaldo", respaldo))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
                    .tooltipBrida(respaldo)
            }
            if estado.torch != nil || estado.torchvision != nil {
                Text(TextosZona02c.t("aceleracion.entorno-comfyui",
                                     estado.python.isEmpty ? TextosZona02c.t("comun.sin-dato") : estado.python,
                                     estado.torch ?? TextosZona02c.t("comun.sin-dato"),
                                     estado.torchvision ?? TextosZona02c.t("comun.sin-dato")))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    @ViewBuilder
    private var contenidoSinEstado: some View {
        switch almacen.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02c.t("aceleracion.cargando"), forma: .lineas)
        case let .error(causa):
            EstadoSinDatos(titulo: TextosZona02c.t("aceleracion.error-leer"),
                           causa: causa, esError: true, accion: TextosZona02c.t("aceleracion.reintentar-lectura")) {
                Task { await almacen.releer() }
            }
        case .listo:
            EmptyView()
        }
    }

    private func confirmacion(_ preparacion: PreparacionAceleracionAppleSilicon) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            ReglaBrida()
            Text(preparacion.esActivacion
                 ? TextosZona02c.t("aceleracion.confirmar-instalar", String(preparacion.commit.prefix(7)), preparacion.licencia)
                 : TextosZona02c.t("aceleracion.confirmar-retirar"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Text(TextosZona02c.t("aceleracion.destino", preparacion.runtime, preparacion.ruta))
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("aceleracion-destino")
            if preparacion.esActivacion, let dependencias = preparacion.dependencias, !dependencias.isEmpty {
                Text(TextosZona02c.t("aceleracion.dependencias-confirmar", dependencias.map(\.texto).joined(separator: ", ")))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if preparacion.red.usa {
                Text(TextosZona02c.t("aceleracion.red", preparacion.red.detalle))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Estilo.espacioControl) {
                Button(preparacion.esActivacion ? TextosZona02c.t("aceleracion.instalar-confirmar") : TextosZona02c.t("aceleracion.retirar-confirmar")) {
                    Task { await almacen.confirmar() }
                }
                .buttonStyle(.bridaPrimario)
                .disabled(almacen.ocupada)
                .accessibilityIdentifier("aceleracion-confirmar")
                Button(TextosZona02c.t("comun.cancelar")) { almacen.cancelar() }
                    .buttonStyle(.bridaSecundario)
                    .disabled(almacen.ocupada)
            }
        }
    }

    private func dato(_ titulo: String, _ valor: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(titulo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            Text(valor).font(Estilo.mono(11)).foregroundStyle(Estilo.texto).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func tono(_ estado: AceleracionAppleSilicon) -> InsigniaBrida.Tono {
        switch estado.estado {
        case .activa: return .activo
        case .desactivada: return .desconocido
        case .noCompatible: return .bloqueado
        case .error: return .error
        }
    }
}

/// La licencia se muestra aparte, como exige la excepción autorizada (GPL-3.0, clase 2).
private struct LicenciaAceleracionAppleSiliconVista: View {
    let estado: AceleracionAppleSilicon?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text("ComfyUI-AppleSilicon-Optimized")
                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
            FilaClaveValor(TextosZona02c.t("aceleracion.campo-licencia"), estado?.licencia ?? TextosZona02c.t("comun.sin-dato"))
            FilaClaveValor(TextosZona02c.t("aceleracion.campo-version"), estado?.textoVersion ?? TextosZona02c.t("comun.sin-dato"))
            FilaClaveValor(TextosZona02c.t("aceleracion.campo-commit"), estado?.commit ?? TextosZona02c.t("comun.sin-dato"))
                .lineLimit(1)
            Text(TextosZona02c.t("aceleracion.licencia-gpl"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let texto = estado?.licenciaURL, let url = URL(string: texto) {
                Link(TextosZona02c.t("aceleracion.abrir-gpl"), destination: url)
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.acento)
            }
            if let ruta = estado?.ruta, !ruta.isEmpty {
                Text(TextosZona02c.t("aceleracion.copia-local", ruta))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
    }
}
