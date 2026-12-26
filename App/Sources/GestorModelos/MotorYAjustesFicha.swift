//
//  MotorYAjustesFicha.swift — qué motor sirve un modelo y por qué, su memoria y lo que Brida ajustó por el uso
//
//  Todo sale de `perfil-rendimiento --json`, que ya trae los textos en el idioma de la app.
//

import GestorModelosCore
import SwiftUI

struct MotorYAjustesFicha: View {
    let modelo: String
    @State private var almacen: AlmacenPerfilesRendimiento
    @State private var tareaCambio: Task<Void, Never>?

    init(modelo: String, almacen: AlmacenPerfilesRendimiento = AlmacenPerfilesRendimiento()) {
        self.modelo = modelo
        _almacen = State(initialValue: almacen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            RotuloDeBloque(TextosZona02c.t("rendimiento.motor-y-ajustes"))
            if let error { textoError(error) }
            if let informe = almacen.informe {
                contenido(informe)
            } else if almacen.fase == .cargando {
                EstadoCargando(seccion: TextosZona02c.t("rendimiento.ficha-cargando"),
                               forma: TextosZona02c.formaCarga("rendimiento.ficha-cargando"))
            }
        }
        .task(id: modelo) { await almacen.cargar() }
        .onDisappear {
            tareaCambio?.cancel()
            tareaCambio = nil
        }
    }

    private var error: String? {
        if case let .error(mensaje) = almacen.fase { mensaje } else { almacen.aviso }
    }

    @ViewBuilder
    private func contenido(_ informe: InformePerfilesRendimiento) -> some View {
        if let motor = informe.motores?[modelo] {
            FilaClaveValor(TextosZona02c.t("rendimiento.motor"), motor.nombre, anchoClave: 104,
                           ausente: DatoAusente(causa: motor.porQue))
            ForEach(motor.capacidades, id: \.capacidad) { capacidad in
                fila(TextosZona02c.t(capacidad.capacidad == "vision" ? "rendimiento.capacidad-vision"
                                                                      : "rendimiento.capacidad-texto"),
                     capacidad.motivo, tinte: capacidad.estado == "fallida" ? Estilo.estadoError : Estilo.textoSecundario)
            }
        }
        if let convivencia = informe.convivencia {
            if let cargado = convivencia.modelos.first(where: { $0.id == modelo }) {
                FilaClaveValor(TextosZona02c.t("rendimiento.memoria-modelo"),
                               TextosZona02c.t("rendimiento.memoria-modelo-valor", FormatoNumeros.gib(cargado.gib),
                                               FormatoNumeros.gib(convivencia.sumaGib)),
                               anchoClave: 104, ausente: cargado.motivo.map { DatoAusente(causa: $0) })
            } else if let espera = convivencia.esperas.first(where: { $0.id == modelo }) {
                FilaClaveValor(TextosZona02c.t("rendimiento.memoria-modelo"), TextosZona02c.t("rendimiento.espera"),
                               anchoClave: 104, ausente: espera.motivo.map { DatoAusente(causa: $0) })
            }
        }
        if let autoajuste = informe.autoajuste {
            EtiquetaBrida(TextosZona02c.t("rendimiento.aprendido")).accessibilityAddTraits(.isHeader)
                .padding(.top, Estilo.espacioControl)
            AjustesAprendidosVista(modelo: modelo, nombre: informe.nombre(de: modelo), autoajuste: autoajuste,
                                   ocupado: almacen.ocupado, cambiar: cambiar)
            if autoajuste.ajustes(de: modelo).isEmpty,
               let ultimo = autoajuste.historial.first(where: { $0.id == modelo }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(AjustesAprendidosVista.resultado(ultimo.resultado)).foregroundStyle(Estilo.texto)
                    Text(ultimo.motivo).foregroundStyle(Estilo.textoSecundario)
                }
                .font(Estilo.ayuda)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            InterruptorBrida(TextosZona02c.t("rendimiento.permitir"), activo: Binding(
                get: { !autoajuste.excluidos.contains(modelo) },
                set: { cambiar(.permitirAjustes(modelo: modelo, $0)) }))
                .disabled(almacen.ocupado)
        }
    }

    private func fila(_ clave: String, _ texto: String, tinte: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(clave, lineas: 2).frame(width: 104, alignment: .leading)
            Text(texto).font(Estilo.ayuda).foregroundStyle(tinte)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func textoError(_ mensaje: String) -> some View {
        Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func cambiar(_ accion: AccionPerfilRendimiento) {
        tareaCambio = Task { _ = await almacen.ajustar(accion) }
    }
}

/// Lo que Brida cambió sola en un modelo, con su motivo, su medida y cómo deshacerlo.
struct AjustesAprendidosVista: View {
    let modelo: String
    let nombre: String
    let autoajuste: AutoajusteRendimiento
    let ocupado: Bool
    let cambiar: (AccionPerfilRendimiento) -> Void

    private var ajustes: [AjusteAprendido] { autoajuste.ajustes(de: modelo) }

    var body: some View {
        if !ajustes.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                ForEach(ajustes, id: \.campo) { ajuste in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ajuste.motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoEnfasis)
                        if let medida = ajuste.medida {
                            Text(medida).font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
                Button(TextosZona02c.t("rendimiento.deshacer")) { cambiar(.deshacer(modelo: modelo)) }
                    .buttonStyle(.bridaSecundario)
                    .disabled(ocupado)
                    .accessibilityLabel(TextosZona02c.t("rendimiento.deshacer-etiqueta", nombre))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func resultado(_ codigo: String) -> String {
        switch codigo {
        case "revertido": TextosZona02c.t("rendimiento.resultado-revertido")
        case "deshecho": TextosZona02c.t("rendimiento.resultado-deshecho")
        default: TextosZona02c.t("rendimiento.resultado-caducado")
        }
    }
}

extension InformePerfilesRendimiento {
    /// Nombre visible de un modelo del informe; su id si no figura en los planes.
    func nombre(de modelo: String) -> String {
        perfiles.lazy.flatMap(\.modelos).first { $0.id == modelo }.map { NombreModelo.visible($0.nombre).nombre }
            ?? NombreModelo.presentable(modelo)
    }
}
