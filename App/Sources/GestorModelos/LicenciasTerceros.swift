//
//  LicenciasTerceros.swift — lo ajeno que viaja en la app, con su licencia
//
//  `terceros.json` lo genera `App/scripts/licencias.py`, que también escribe el archivo de licencias y el
//  inventario del paquete. La hoja solo lo lee: aquí no se declara ninguna licencia a mano.
//

import Foundation
import SwiftUI

nonisolated struct ComponenteTercero: Decodable, Identifiable, Sendable, Equatable {
    enum Tipo: String, Decodable, CaseIterable, Sendable {
        case interprete, programa, swift, crate, python, biblioteca, modelo, fuente, iconos, marcas

        var titulo: String {
            switch self {
            case .interprete: TextosZona02c.t("acerca.licencias.tipo.interprete")
            case .programa: TextosZona02c.t("acerca.licencias.tipo.programa")
            case .swift: TextosZona02c.t("acerca.licencias.tipo.swift")
            case .crate: TextosZona02c.t("acerca.licencias.tipo.crate")
            case .python: TextosZona02c.t("acerca.licencias.tipo.python")
            case .biblioteca: TextosZona02c.t("acerca.licencias.tipo.biblioteca")
            case .modelo: TextosZona02c.t("acerca.licencias.tipo.modelo")
            case .fuente: TextosZona02c.t("acerca.licencias.tipo.fuente")
            case .iconos: TextosZona02c.t("acerca.licencias.tipo.iconos")
            case .marcas: TextosZona02c.t("acerca.licencias.tipo.marcas")
            }
        }
    }

    let nombre: String
    let tipo: Tipo
    let version: String?
    let licencia: String
    let origen: String?
    let dentroDe: String?
    let textos: [String]

    init(nombre: String, tipo: Tipo, version: String?, licencia: String, origen: String?, dentroDe: String?,
         textos: [String]) {
        self.nombre = nombre
        self.tipo = tipo
        self.version = version
        self.licencia = licencia
        self.origen = origen
        self.dentroDe = dentroDe
        self.textos = textos
    }

    var id: String { [tipo.rawValue, dentroDe ?? "", nombre, version ?? ""].joined(separator: "/") }

    private enum CodingKeys: String, CodingKey {
        case nombre, tipo, version, licencia, origen, textos
        case dentroDe = "dentro_de"
    }

    /// Las licencias sin código SPDX se guardan con el prefijo `LicenseRef-`, que no dice nada a quien lee.
    var licenciaVisible: String {
        licencia == "LicenseRef-marca-de-terceros"
            ? TextosZona02c.t("acerca.licencias.marca") : licencia.replacingOccurrences(of: "LicenseRef-", with: "")
    }

    var procedencia: String {
        let tipo = tipo.titulo
        guard let dentroDe else { return tipo }
        return TextosZona02c.t("acerca.licencias.dentro-de", tipo, dentroDe)
    }
}

nonisolated struct InventarioTerceros: Decodable, Sendable {
    /// Primero lo que viaja por sí mismo; detrás, lo que cada paquete lleva compilado dentro.
    let componentes: [ComponenteTercero]
    let textos: [String: String]

    private struct Pieza: Decodable {
        let nombre: String
        let tipo: ComponenteTercero.Tipo
        let version: String?
        let licencia: String
        let origen: String?
        let textos: [String]?
    }

    private struct Paquete: Decodable {
        let nombre: String
        let textos: [String]
        let incluye: [Pieza]?
    }

    private enum CodingKeys: String, CodingKey {
        case componentes, textos
    }

    init(from decoder: any Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        textos = try contenedor.decode([String: String].self, forKey: .textos)
        let paquetes = try contenedor.decode([Paquete].self, forKey: .componentes)
        // Sin avisos propios, los de la pieza van dentro de los del paquete que la lleva.
        let piezas = paquetes.flatMap { paquete in
            (paquete.incluye ?? []).map { pieza in
                ComponenteTercero(nombre: pieza.nombre, tipo: pieza.tipo, version: pieza.version,
                                  licencia: pieza.licencia, origen: pieza.origen, dentroDe: paquete.nombre,
                                  textos: pieza.textos ?? paquete.textos)
            }
        }
        componentes = try contenedor.decode([ComponenteTercero].self, forKey: .componentes) + piezas
    }

    static func leer() -> InventarioTerceros? {
        guard let ruta = Bundle.module.url(forResource: "terceros", withExtension: "json") else { return nil }
        return try? JSONDecoder().decode(InventarioTerceros.self, from: Data(contentsOf: ruta))
    }

    /// Todas las palabras de la consulta tienen que aparecer, sin distinguir tildes ni mayúsculas.
    func buscar(_ consulta: String) -> [ComponenteTercero] {
        let palabras = consulta.split(whereSeparator: \.isWhitespace)
        guard !palabras.isEmpty else { return componentes }
        return componentes.filter { componente in
            let ficha = [componente.nombre, componente.version, componente.licenciaVisible, componente.procedencia]
                .compactMap(\.self).joined(separator: " ")
            return palabras.allSatisfy { ficha.localizedStandardContains($0) }
        }
    }

    func licencias(de componente: ComponenteTercero) -> [String] {
        componente.textos.compactMap { textos[$0] }
    }
}

struct HojaLicenciasTerceros: View {
    private enum Fase {
        case cargando
        case lista(InventarioTerceros)
        case ilegible
    }

    @State private var fase = Fase.cargando
    @State private var consulta: String
    @State private var abierto: String?

    init(consulta: String = "", abierto: String? = nil) {
        _consulta = State(initialValue: consulta)
        _abierto = State(initialValue: abierto)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            switch fase {
            case .cargando:
                EstadoCargando(seccion: TextosZona02c.t("acerca.licencias.cargando"), forma: .listaFilas)
            case .ilegible:
                EstadoSinDatos(titulo: TextosZona02c.t("acerca.licencias.ilegible"),
                               causa: TextosZona02c.t("acerca.licencias.ilegible-causa"), esError: true)
            case .lista(let inventario):
                contenido(inventario)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .task {
            let leido = await Task.detached(priority: .userInitiated) { InventarioTerceros.leer() }.value
            fase = leido.map(Fase.lista) ?? .ilegible
        }
    }

    @ViewBuilder
    private func contenido(_ inventario: InventarioTerceros) -> some View {
        let encontrados = inventario.buscar(consulta)
        Text(TextosZona02c.t("acerca.licencias.detalle", String(inventario.componentes.count)))
            .font(Estilo.descripcion)
            .foregroundStyle(Estilo.textoCuerpo)
            .fixedSize(horizontal: false, vertical: true)
        CampoBusquedaBrida(texto: $consulta, indicacion: TextosZona02c.t("acerca.licencias.buscar"),
                           identificadorAccesibleCampo: "acerca-licencias-buscar", anchoMaximo: .infinity)
        if encontrados.isEmpty {
            EstadoSinDatos(titulo: TextosZona02c.t("acerca.licencias.sin-resultados", consulta),
                           causa: TextosZona02c.t("acerca.licencias.sin-resultados-causa"), esError: false,
                           accion: TextosZona02c.t("acerca.licencias.ver-todos"), refrescar: { consulta = "" })
        } else {
            ListaBrida(encontrados) { componente in
                FilaTercero(componente: componente, abierta: abierto == componente.id,
                            licencias: abierto == componente.id ? inventario.licencias(de: componente) : []) {
                    abierto = abierto == componente.id ? nil : componente.id
                }
            }
        }
    }
}

private struct FilaTercero: View {
    let componente: ComponenteTercero
    let abierta: Bool
    let licencias: [String]
    let alternar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Button(action: alternar) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    IconoPixel(abierta ? .desplegableAbierto : .desplegableCerrado)
                        .foregroundStyle(Estilo.iconoTerciario)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text([componente.nombre, componente.version].compactMap(\.self).joined(separator: " "))
                            .font(Estilo.mono(13))
                            .foregroundStyle(Estilo.texto)
                        Text(componente.procedencia)
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                    }
                    Spacer(minLength: Estilo.espacioGrupo)
                    Text(componente.licenciaVisible)
                        .font(Estilo.mono(12))
                        .foregroundStyle(Estilo.textoCuerpo)
                        .multilineTextAlignment(.trailing)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -Estilo.espacioMicro))
            .accessibilityElement(children: .combine)
            .accessibilityValue(TextosZona02c.t(abierta ? "acerca.licencias.abierta" : "acerca.licencias.cerrada"))
            if abierta {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    if let origen = componente.origen {
                        Text(origen).font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                    }
                    ForEach(licencias.indices, id: \.self) { indice in
                        if indice > 0 { ReglaBrida() }
                        Text(licencias[indice])
                            .font(Estilo.mono(11))
                            .foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .seleccionBrida()
                .padding(Estilo.espacioGrupo)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Estilo.relleno, in: Estilo.forma(.control))
            }
        }
    }
}
