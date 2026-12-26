//
//  VistaAlmacenamiento+Conversaciones.swift — conversaciones guardadas y archivos borrados que siguen ocupando
//
//  Los motores guardan en disco lo que un modelo ya ha leído. Aquí se ve cuánto ocupa cada uno, el límite para
//  todos y cómo vaciarlo. Vaciar es liberar esa línea de «Optimizar espacio»: la misma previa y la misma confirmación.
//

import GestorModelosCore
import SwiftUI

struct PanelConversaciones: View {
    let almacen: AlmacenEspacio
    let vaciar: (String) -> Void

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("espacio.conversaciones"), detalle: TextosZona02d.t("espacio.conversaciones-detalle")) {
            if let respuesta = almacen.conversaciones {
                cabecera(respuesta)
                let filas = respuesta.conversaciones ?? []
                if filas.isEmpty {
                    Text(TextosZona02d.t("espacio.conversaciones-vacio"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                } else {
                    VStack(spacing: 0) {
                        ForEach(filas) { fila in
                            ReglaBrida()
                            filaConversaciones(fila)
                        }
                    }
                }
                if let error = almacen.errorConversaciones {
                    Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
                }
            } else if let error = almacen.errorConversaciones {
                EstadoSinDatos(titulo: TextosZona02d.t("espacio.conversaciones-error"), causa: error, esError: true) {
                    Task { await almacen.cargarConversaciones() }
                }
            } else {
                EstadoCargando(seccion: TextosZona02d.t("espacio.conversaciones-cargando"), forma: .lineas)
                    .frame(minHeight: Estilo.escalado(170), alignment: .top)
            }
        }
    }

    private func cabecera(_ respuesta: RespuestaConversaciones) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            Text(PresentacionConversaciones.ocupan(respuesta))
                .font(Estilo.valorTarjeta).foregroundStyle(Estilo.texto).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            MenuBrida(TextosZona02d.t("espacio.limite"), opciones: PresentacionConversaciones.opciones(respuesta),
                      seleccion: Binding(get: { PresentacionConversaciones.elegida(respuesta) },
                                         set: { nueva in Task { await almacen.fijarLimite(gib: nueva) } }))
                .disabled(almacen.guardandoLimite)
        }
    }

    private func filaConversaciones(_ fila: ConversacionesDeModelo) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 2) {
                Text(PresentacionConversaciones.nombre(fila))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.middle)
                Text(PresentacionConversaciones.detalle(fila))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Text(PresentacionConversaciones.parte(fila))
                .font(Estilo.mono(13)).monospacedDigit().foregroundStyle(Estilo.texto).fixedSize()
            if fila.porVaciar == true {
                Text(TextosZona02d.t("espacio.por-vaciar")).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
            } else {
                Button(TextosZona02d.t("espacio.vaciar")) { vaciar(fila.ruta) }
                    .buttonStyle(.bridaSecundario)
                    .disabled(fila.bytes == 0)
                    .accessibilityLabel(TextosZona02d.t("espacio.vaciar-de", PresentacionConversaciones.nombre(fila)))
            }
        }
        .padding(.vertical, Estilo.espacioControl)
    }
}

/// Lo que se dice del límite y de cada fila. Sin vista, para poder probarlo.
enum PresentacionConversaciones {
    /// En GiB, que es lo que se guarda: se leen 15, 30,1, 60,1, 99,9 y 199,7 GB.
    private static let preparados = [14, 28, 56, 93, 186]

    static func ocupan(_ respuesta: RespuestaConversaciones) -> String {
        let ocupado = FormatoNumeros.bytes(siSeSabe: respuesta.bytes)
        guard let limite = respuesta.limiteGiB else { return ocupado }
        return TextosZona02d.t("espacio.conversaciones-ocupan", ocupado, FormatoNumeros.bytes(gib: limite))
    }

    /// `nil` es «automático»; `0`, no guardar nada. Un límite puesto a mano fuera de la lista también se ofrece.
    static func opciones(_ respuesta: RespuestaConversaciones) -> [(valor: Int?, titulo: String)] {
        let automatico = respuesta.automatico == true && respuesta.limiteGiB != nil
            ? TextosZona02d.t("espacio.limite-auto", FormatoNumeros.bytes(gib: respuesta.limiteGiB ?? 0)) : TextosZona02d.t("espacio.limite-auto-solo")
        let valores = Set(preparados + [elegida(respuesta)].compactMap { $0 }).subtracting([0]).sorted()
        return [(nil, automatico)] + valores.map { ($0, FormatoNumeros.bytes(gib: Double($0))) } + [(0, TextosZona02d.t("espacio.limite-nada"))]
    }

    static func elegida(_ respuesta: RespuestaConversaciones) -> Int? {
        respuesta.automatico == false ? respuesta.limiteGiB.map { Int($0) } : nil
    }

    static func nombre(_ fila: ConversacionesDeModelo) -> String {
        guard let modelo = fila.modelo else { return fila.nombreMotor ?? fila.motor }
        return PresentacionEvento.nombreDeModelo(nombre: fila.nombre, id: modelo)
    }

    static func detalle(_ fila: ConversacionesDeModelo) -> String {
        [fila.modelo == nil ? nil : fila.nombreMotor ?? fila.motor,
         fila.ajena == true ? TextosZona02d.t("espacio.ajena") : nil,
         fila.huerfana == true && fila.sinModelo != true ? TextosZona02d.t("espacio.huerfana") : nil,
         fila.enMarcha == true ? TextosZona02d.t("espacio.en-marcha") : nil,
         fila.sinModelo == true ? TextosZona02d.t("espacio.sin-modelo") : nil,
         fila.fijado == true ? TextosZona02d.t("espacio.fijado") : nil].compactMap { $0 }.joined(separator: " · ")
    }

    static func parte(_ fila: ConversacionesDeModelo) -> String {
        guard let limite = fila.limiteGiB else { return FormatoNumeros.bytes(fila.bytes) }
        return TextosZona02d.t("espacio.parte", FormatoNumeros.bytes(fila.bytes), FormatoNumeros.bytes(gib: limite))
    }
}

/// Espacio que no aparece en ninguna carpeta: lo retiene un programa con archivos ya borrados.
struct PanelEspacioRetenido: View {
    let retenido: RespuestaEspacioRetenido

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("espacio.retenido-titulo", FormatoNumeros.bytes(retenido.bytes)),
                   detalle: TextosZona02d.t("espacio.retenido-detalle")) {
            VStack(spacing: 0) {
                ForEach(retenido.programas) { programa in
                    ReglaBrida()
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(programa.nombreModelo.map { TextosZona02d.t("comun.formato-dos-partes", programa.programa, $0) }
                                 ?? programa.programa)
                                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.middle)
                            if let queHacer = programa.queHacer {
                                Text(queHacer).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                        Text(FormatoNumeros.bytes(programa.bytes))
                            .font(Estilo.mono(13)).monospacedDigit().foregroundStyle(Estilo.texto).fixedSize()
                    }
                    .padding(.vertical, Estilo.espacioControl)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
