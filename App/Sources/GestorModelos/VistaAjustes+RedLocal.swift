//
//  VistaAjustes+RedLocal.swift — abrir los modelos a otros equipos de la red, y cerrarlos con un clic
//
//  De fábrica está cerrada. La primera vez se lee qué supone antes de abrir; después, no se vuelve a
//  preguntar. La clave no se enseña: se copia, y solo entonces se pide.
//

import AppKit
import GestorModelosCore
import SwiftUI

@Observable
@MainActor
final class AlmacenRedLocal {
    enum Cambio { case abriendo, cerrando }

    private let cliente: BackendCliente
    private(set) var red: RespuestaRedLocal?
    private(set) var cambio: Cambio?
    /// Lo que hay que leer antes de abrir; mientras se enseña no hay nada abierto.
    private(set) var avisoPendiente: String?
    private(set) var fallo: String?
    private(set) var claveCopiada = false

    init(cliente: BackendCliente = BackendCliente()) { self.cliente = cliente }

    var abierta: Bool { red?.abierta == true }

    func cargar() async {
        guard cambio == nil else { return }
        do {
            red = try await cliente.redLocal()
            fallo = red?.error?.mensaje
        } catch {
            fallo = TextosZona02c.t("red-local.sin-leer")
        }
    }

    func alternar(_ abrir: Bool) async {
        if !abrir { return await cerrar() }
        if let aviso = red?.aviso {
            avisoPendiente = aviso
        } else {
            await self.abrir(entendido: false)
        }
    }

    func aceptarAviso() async { await abrir(entendido: true) }
    func cancelarAviso() { avisoPendiente = nil }

    private func abrir(entendido: Bool) async {
        await cambiar(.abriendo) { try await $0.abrirRedLocal(entendido: entendido) }
    }

    private func cerrar() async {
        await cambiar(.cerrando) { try await $0.cerrarRedLocal() }
    }

    private func cambiar(_ nuevo: Cambio, _ orden: (BackendCliente) async throws -> RespuestaRedLocal) async {
        guard cambio == nil else { return }
        cambio = nuevo
        avisoPendiente = nil
        claveCopiada = false
        defer { cambio = nil }
        do {
            red = try await orden(cliente)
            fallo = red?.error?.mensaje
        } catch {
            fallo = TextosZona02c.t("red-local.fallo")
        }
    }

    func copiarClave(en portapapeles: NSPasteboard = .general) async {
        do {
            let clave = try await cliente.claveRedLocal()
            portapapeles.clearContents()
            portapapeles.setString(clave, forType: .string)
            // Las apps que guardan un historial del portapapeles saben que esto no se guarda.
            portapapeles.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            claveCopiada = true
        } catch {
            fallo = TextosZona02c.t("red-local.sin-clave")
        }
    }
}

struct RedLocalAjustesVista: View {
    @State private var almacen: AlmacenRedLocal

    init(almacen: AlmacenRedLocal? = nil) { _almacen = State(initialValue: almacen ?? AlmacenRedLocal()) }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("red-local.titulo"), detalle: TextosZona02c.t("red-local.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(spacing: Estilo.espacioGrupo) {
                    InterruptorBrida(TextosZona02c.t("red-local.interruptor"), activo: Binding(
                        get: { almacen.abierta },
                        set: { abrir in
                            if almacen.avisoPendiente != nil { almacen.cancelarAviso() } else { Task { await almacen.alternar(abrir) } }
                        }))
                    .disabled(almacen.red == nil || almacen.cambio != nil)
                    .accessibilityValue(textoEstado)
                    if almacen.abierta || almacen.cambio != nil {
                        InsigniaBrida(textoEstado, tono: tono).accessibilityIdentifier("red-local-estado")
                    } else {
                        nota(textoEstado, Estilo.textoSecundario).accessibilityIdentifier("red-local-estado")
                    }
                    Spacer(minLength: 0)
                }
                // Siempre a la vista, no solo la primera vez que se abre.
                nota(TextosZona02c.t("red-local.sin-cifrar"), almacen.abierta ? Estilo.estadoTrabajando : Estilo.textoSecundario)
                    .accessibilityIdentifier("red-local-sin-cifrar")
                if let aviso = almacen.avisoPendiente { confirmacion(aviso) }
                if almacen.abierta, let red = almacen.red { acceso(red) }
                if let fallo = almacen.fallo {
                    nota(fallo, Estilo.estadoError).accessibilityIdentifier("red-local-fallo")
                }
            }
        }
        .anclaAjuste("red-local.panel")
        .task {
            await LecturaAlEntrar.leer(almacen) { await almacen.cargar() }
            // Abierta, se comprueba de vez en cuando que siga contestando; cerrada no hay nada que mirar.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled, almacen.abierta { await almacen.cargar() }
            }
        }
    }

    private func confirmacion(_ aviso: String) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(aviso)
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02c.t("red-local.abrir")) { Task { await almacen.aceptarAviso() } }
                    .buttonStyle(.bridaPrimario)
                Button(TextosZona02c.t("comun.cancelar")) { almacen.cancelarAviso() }
                    .buttonStyle(.bridaSecundario)
            }
        }
    }

    @ViewBuilder
    private func acceso(_ red: RespuestaRedLocal) -> some View {
        ReglaBrida()
        ForEach(red.direcciones, id: \.self) { direccion in
            FilaClaveValor(TextosZona02c.t("red-local.direccion"), direccion, anchoClave: Estilo.anchoClaveMedia)
                .seleccionBrida()
        }
        if let desde = red.desde {
            FilaClaveValor(TextosZona02c.t("red-local.desde"), FormatoNumeros.fecha(texto: desde), anchoClave: Estilo.anchoClaveMedia)
        }
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02c.t(almacen.claveCopiada ? "red-local.clave-copiada" : "red-local.copiar-clave")) {
                Task { await almacen.copiarClave() }
            }
            .buttonStyle(.bridaSecundario)
            Spacer(minLength: 0)
        }
        nota(TextosZona02c.t("red-local.uso"), Estilo.textoSecundario)
    }

    private var textoEstado: String {
        switch almacen.cambio {
        case .abriendo: return TextosZona02c.t("red-local.abriendo")
        case .cerrando: return TextosZona02c.t("red-local.cerrando")
        case nil: break
        }
        guard let red = almacen.red else { return TextosZona02c.t("comun.sin-dato") }
        guard red.abierta else { return TextosZona02c.t("red-local.cerrada") }
        return TextosZona02c.t(red.atiende ? "red-local.abierta" : "red-local.sin-respuesta")
    }

    private var tono: InsigniaBrida.Tono {
        if almacen.cambio != nil { return .trabajando }
        return almacen.red?.atiende == true ? .activo : .error
    }

    private func nota(_ texto: String, _ color: Color) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var redLocal: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "red-local", titulo: TextosZona02c.t("red-local.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "red-local.panel", control: TextosZona02c.t("red-local.interruptor"),
                    terminos: ["red", "lan", "wifi", "wi-fi", "otro equipo", "iPad", "iPhone", "network", "局域网", "clave", "abrir"]),
            ])
    }
}
