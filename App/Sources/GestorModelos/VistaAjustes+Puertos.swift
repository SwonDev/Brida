//
//  VistaAjustes+Puertos.swift — por dónde se conectan los programas y qué puertos usan los modelos
//
//  Los puertos los elige Brida. Aquí se ven y se cambia el rango de los modelos; el de cada programa
//  se muda solo si otro lo ocupa, y entonces se dice.
//

import GestorModelosCore
import SwiftUI

@Observable
@MainActor
final class AlmacenPuertos {
    private let cliente: BackendCliente
    private(set) var puertos: RespuestaPuertos?
    private(set) var aplicando = false
    private(set) var aviso: String?
    private(set) var avisoEsError = false

    init(cliente: BackendCliente = BackendCliente()) { self.cliente = cliente }

    /// Los dos números escritos; nil si no forman un rango. Lo demás lo comprueba el backend, que dice por qué no vale.
    static func rango(inicio: String, fin: String) -> RangoPuertos? {
        let numeros = [inicio, fin].map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let inicio = numeros[0], let fin = numeros[1], inicio > 0, inicio <= fin else { return nil }
        return RangoPuertos(inicio: inicio, fin: fin)
    }

    func cargar() async {
        do {
            puertos = try await cliente.puertos()
            if avisoEsError { (aviso, avisoEsError) = (nil, false) }   // el de «guardado» se queda
        } catch {
            avisar(TextosZona02c.t("puertos.sin-leer"), error: true)
        }
    }

    func cambiar(inicio: String, fin: String) async -> Bool {
        guard let rango = Self.rango(inicio: inicio, fin: fin) else {
            avisar(TextosZona02c.t("puertos.rango-numeros"), error: true)
            return false
        }
        return await aplicar(rango)
    }

    func volverAlDeFabrica() async { _ = await aplicar(nil) }

    private func aplicar(_ rango: RangoPuertos?) async -> Bool {
        guard !aplicando else { return false }
        aplicando = true
        defer { aplicando = false }
        do {
            let respuesta = try await cliente.cambiarRangoPuertos(rango)
            puertos = respuesta
            avisar(respuesta.error?.mensaje ?? TextosZona02c.t("puertos.guardado"), error: respuesta.error != nil)
            return respuesta.error == nil
        } catch {
            avisar(TextosZona02c.t("red-local.fallo"), error: true)
            return false
        }
    }

    private func avisar(_ texto: String, error: Bool) {
        aviso = texto
        avisoEsError = error
    }
}

struct PuertosAjustesVista: View {
    @State private var almacen: AlmacenPuertos
    @State private var inicio = ""
    @State private var fin = ""

    init(almacen: AlmacenPuertos? = nil) { _almacen = State(initialValue: almacen ?? AlmacenPuertos()) }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("puertos.titulo"), detalle: TextosZona02c.t("puertos.detalle")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                if let puertos = almacen.puertos {
                    programas(puertos)
                    ReglaBrida()
                    rango(puertos)
                } else if almacen.aviso == nil {
                    EstadoCargando(seccion: TextosZona02c.t("puertos.cargando"), forma: .lineas)
                }
                if let aviso = almacen.aviso {
                    nota(aviso, almacen.avisoEsError ? Estilo.estadoError : Estilo.textoSecundario)
                        .accessibilityIdentifier("puertos-aviso")
                }
            }
        }
        .anclaAjuste("puertos.panel")
        .task { await LecturaAlEntrar.leer(almacen) { await almacen.cargar() } }
    }

    @ViewBuilder
    private func programas(_ puertos: RespuestaPuertos) -> some View {
        ForEach(puertos.programas) { programa in
            FilaClaveValor(programa.nombre,
                           programa.mudado
                               ? TextosZona02c.t("puertos.mudado", String(programa.puerto), String(programa.deFabrica))
                               : String(programa.puerto),
                           anchoClave: Estilo.anchoClaveMedia)
        }
        let pendientes = puertos.programas.filter(\.pendiente).map(\.nombre)
        if !pendientes.isEmpty {
            nota(TextosZona02c.t("puertos.pendiente", pendientes.formatted(.list(type: .and).locale(IdiomaApp.localeActiva))),
                 Estilo.estadoError)
                .accessibilityIdentifier("puertos-pendiente")
        } else if puertos.programas.contains(where: \.mudado) {
            nota(TextosZona02c.t("puertos.mudado-explicacion"), Estilo.textoSecundario)
        }
    }

    @ViewBuilder
    private func rango(_ puertos: RespuestaPuertos) -> some View {
        FilaClaveValor(TextosZona02c.t("puertos.rango"), "\(puertos.rango.inicio)–\(puertos.rango.fin)",
                       anchoClave: Estilo.anchoClaveMedia)
        HStack(spacing: Estilo.espacioControl) {
            campo(String(puertos.rango.inicio), $inicio, "puertos.rango-inicio")
            campo(String(puertos.rango.fin), $fin, "puertos.rango-fin")
            Button(TextosZona02c.t("puertos.cambiar"), action: cambiar)
                .buttonStyle(.bridaSecundario)
                .disabled(inicio.isEmpty && fin.isEmpty)
            if puertos.rango != puertos.rangoDeFabrica {
                Button(TextosZona02c.t("puertos.de-fabrica", String(puertos.rangoDeFabrica.inicio), String(puertos.rangoDeFabrica.fin))) {
                    Task { await almacen.volverAlDeFabrica() }
                }
                .buttonStyle(.bridaSecundario)
            }
        }
        .disabled(almacen.aplicando)
        nota(TextosZona02c.t("puertos.rango-explicacion"), Estilo.textoSecundario)
    }

    private func campo(_ actual: String, _ texto: Binding<String>, _ clave: String) -> some View {
        CampoTextoBrida(actual, texto: texto)
            .frame(width: 88)
            .accessibilityLabel(TextosZona02c.t(clave))
            .onSubmit(cambiar)
    }

    /// Un campo vacío conserva el valor que enseña.
    private func cambiar() {
        guard let actual = almacen.puertos?.rango else { return }
        Task {
            if await almacen.cambiar(inicio: inicio.isEmpty ? String(actual.inicio) : inicio,
                                     fin: fin.isEmpty ? String(actual.fin) : fin) {
                inicio = ""
                fin = ""
            }
        }
    }

    private func nota(_ texto: String, _ color: Color) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var puertos: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "puertos", titulo: TextosZona02c.t("puertos.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "puertos.panel", control: TextosZona02c.t("puertos.control"),
                    terminos: ["puerto", "rango", "8790", "8810", "port", "range", "端口", "ocupado", "conexión", "programas"]),
            ])
    }
}
