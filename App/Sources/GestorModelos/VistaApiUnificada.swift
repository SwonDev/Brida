//
//  VistaApiUnificada.swift — interruptor «API local unificada» en Motores › Servidores
//
//  Un solo interruptor que refleja el estado real del backend, la dirección que
//  otras aplicaciones deben usar, las métricas que publica la API y la opción de
//  arrancar al iniciar sesión, que solo se instala tras confirmar lo que hace.
//  Etiquetas y acciones salen del almacén; la explicación del arranque, del backend.
//

import GestorModelosCore
import SwiftUI

struct PanelApiUnificada: View {
    @State private var almacen = AlmacenApiUnificada()

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("api-unificada.titulo"),
                   detalle: TextosZona02c.t("api-unificada.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                interruptor
                contenido
                if let aviso = almacen.aviso {
                    Text(aviso)
                        .font(Estilo.ayuda)
                        .foregroundStyle(almacen.avisoEsError ? Estilo.estadoError : Estilo.textoSecundario)
                        .accessibilityIdentifier("api-unificada-aviso")
                }
                arranqueAlIniciar
            }
        }
        .task {
            // Mientras la pestaña está abierta se relee el estado; al salir, el bucle se cancela.
            await almacen.cargar()
            if almacen.modoCaptura == "explicacion" {
                await almacen.prepararArranque(activar: true)
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { break }
                await almacen.cargar()
            }
        }
    }

    // MARK: Interruptor

    private var interruptor: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                InterruptorBrida(almacen.etiquetaInterruptor, activo: Binding(
                    get: { almacen.procesoPresente },
                    set: { _ in Task { await almacen.alternar() } }))
                .disabled(almacen.ocupada || almacen.estado == nil)
                .accessibilityLabel(TextosZona02c.t("api-unificada.titulo"))
                .accessibilityValue(textoEstado)

                InsigniaBrida(textoEstado, tono: tonoEstado)
                    .accessibilityIdentifier("api-unificada-estado")
                if estadoVisible != .enMarcha,
                   let puerto = EjemploApiLocal.puertoEfectivo(puerto: almacen.estado?.puerto,
                                                               baseUrl: almacen.estado?.url) {
                    Text(TextosZona02c.t("api-unificada.puerto", String(puerto)))
                        .font(Estilo.procedencia)
                        .monospacedDigit()
                        .foregroundStyle(Estilo.textoSecundario)
                }
                Spacer(minLength: 0)
            }
            if almacen.estado?.origen == "arranque", almacen.procesoPresente, !almacen.ocupada {
                Text(TextosZona02c.t("api-unificada.gestionada-arranque"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var estadoVisible: EstadoVisibleServidorApi? {
        almacen.estado.map { EstadoVisibleServidorApi.desde($0.estadoApp) }
    }

    private var textoEstado: String {
        if almacen.ocupada {
            switch almacen.accion {
            case .iniciando: return TextosZona02c.t("api-unificada.arrancando")
            case .parando: return TextosZona02c.t("api-unificada.deteniendo")
            case .instalando: return TextosZona02c.t("api-unificada.instalando")
            case .retirando: return TextosZona02c.t("api-unificada.retirando")
            case nil: return ""
            }
        }
        if let estadoVisible {
            return estadoVisible.etiqueta
        }
        return almacen.fase == .cargando ? TextosZona02c.t("api-unificada.leyendo") : TextosZona02c.t("comun.sin-dato")
    }

    private var tonoEstado: InsigniaBrida.Tono {
        if almacen.ocupada { return .trabajando }
        switch estadoVisible {
        case .enMarcha: return .activo
        case .parado, nil: return almacen.fase == .cargando ? .trabajando : .desconocido
        case .puertoOcupado, .error: return .error
        }
    }

    // MARK: Contenido según fase

    @ViewBuilder
    private var contenido: some View {
        switch almacen.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02c.t("api-unificada.cargando"), forma: .lineas)
        case let .error(causa):
            EstadoSinDatos(titulo: TextosZona02c.t("api-unificada.error-leer"),
                           causa: causa, esError: true, accion: TextosZona02c.t("aceleracion.reintentar-lectura")) {
                Task { await almacen.releer() }
            }
        case .listo:
            if let estado = almacen.estado {
                detalle(estado)
            }
        }
    }

    @ViewBuilder
    private func detalle(_ estado: RespuestaUnificada) -> some View {
        switch EstadoVisibleServidorApi.desde(estado.estadoApp) {
        case .parado:
            EstadoSinDatos(titulo: TextosZona02c.t("api-unificada.parada"),
                           causa: TextosZona02c.t("api-unificada.parada-causa"),
                           esError: false, accion: TextosZona02c.t("actualizaciones.volver-a-leer")) {
                Task { await almacen.releer() }
            }
        case let .puertoOcupado(mensaje):
            let tituloPuerto = estado.puerto.map { TextosZona02c.t("api-unificada.puerto-ocupado-num", String($0)) } ?? TextosZona02c.t("api-unificada.puerto-ocupado")
            EstadoSinDatos(titulo: tituloPuerto,
                           causa: ErrorLegible.legible(mensaje),
                           esError: true,
                           accion: estado.pid != nil ? TextosZona02c.t("aceleracion.reintentar-lectura") : TextosZona02c.t("comun.reintentar")) {
                Task {
                    if estado.pid != nil {
                        await almacen.releer()
                    } else {
                        await almacen.alternar()
                    }
                }
            }
        case let .error(mensaje):
            if estado.pid != nil {
                // Hay proceso: se detiene con el interruptor o se vuelve a leer su estado.
                EstadoSinDatos(titulo: TextosZona02c.t("api-unificada.no-responde"), causa: ErrorLegible.legible(mensaje), esError: true,
                               accion: TextosZona02c.t("aceleracion.reintentar-lectura")) {
                    Task { await almacen.releer() }
                }
            } else {
                EstadoSinDatos(titulo: TextosZona02c.t("api-unificada.no-arranco"), causa: ErrorLegible.legible(mensaje),
                               esError: true, accion: TextosZona02c.t("comun.reintentar")) {
                    Task { await almacen.alternar() }
                }
            }
        case .enMarcha:
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                direccion(estado)
                metricas(estado)
                if estado.modelos.isEmpty, (estado.peticiones ?? 0) == 0 {
                    Text(TextosZona02c.t("api-unificada.sin-peticiones"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func direccion(_ estado: RespuestaUnificada) -> some View {
        let url = estado.url ?? ""
        let modeloReal = estado.modelos.first ?? TextosZona02c.t("api-unificada.modelo-placeholder")
        let modeloVisible = estado.modelos.first.map(NombreModelo.presentable) ?? TextosZona02c.t("api-unificada.ninguno-publicado")
        return BloqueEjemploApiLocal(
            baseUrl: url,
            puerto: estado.puerto,
            modeloId: modeloReal,
            modeloVisible: modeloVisible,
            etiquetaServidor: TextosZona02c.t("api-unificada.etiqueta-servidor"),
            mostrarConfigOpenAI: true
        )
    }

    private func metricas(_ estado: RespuestaUnificada) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            dato(TextosZona02c.t("api-unificada.peticiones"), estado.peticiones.map(String.init) ?? TextosZona02c.t("comun.sin-dato"))
            dato(TextosZona02c.t("api-unificada.velocidad"), estado.tokPorS.map { "\(FormatoNumeros.decimal($0, fraccion: 1...1)) tok/s" } ?? TextosZona02c.t("api-unificada.sin-medidas"))
            if let modelosAdicionales = EjemploApiLocal.resumenModelosAdicionales(
                estado.modelos,
                presentar: NombreModelo.presentable
            ) {
                dato(TextosZona02c.t("api-unificada.modelos-servidos"), modelosAdicionales)
            }
        }
    }

    private func dato(_ titulo: String, _ valor: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(titulo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            Text(valor).font(Estilo.fuente(.valor)).foregroundStyle(Estilo.texto).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Arranque al iniciar sesión

    @ViewBuilder
    private var arranqueAlIniciar: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if let preparado = almacen.arranquePreparado {
                // La explicación (con puerto, memoria y cómo quitarlo) la decide el backend.
                Text(preparado.explicacion)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Estilo.espacioControl) {
                    Button(preparado.activar ? TextosZona02c.t("aceleracion.instalar-confirmar") : TextosZona02c.t("aceleracion.retirar-confirmar")) {
                        Task { await almacen.confirmarArranque() }
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(almacen.ocupada)
                    Button(TextosZona02c.t("comun.cancelar")) { almacen.cancelarArranque() }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.ocupada)
                }
            } else {
                HStack(spacing: Estilo.espacioControl) {
                    InterruptorBrida(TextosZona02c.t("api-unificada.arrancar-inicio"), activo: Binding(
                        get: { almacen.estado?.arranqueAlIniciar ?? false },
                        set: { nuevo in Task { await almacen.prepararArranque(activar: nuevo) } }))
                    .disabled(almacen.ocupada || almacen.estado == nil)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}
