//
//  ServiciosBarra.swift — los servicios de búsqueda y clasificación en marcha y lo que ocupan
//
//  Salen del registro de motores y se cuentan igual que en `estado-app`: quien escucha en su puerto o tiene
//  abierto su socket, con todo lo que ha arrancado. No se les pregunta nada: algunos se apagan solos al quedar en
//  reposo y una consulta contaría como uso.
//

import Foundation
import GestorModelosCore
import SwiftUI

public struct ServicioBarra: Identifiable, Sendable, Equatable {
    public let id: String
    public let nombre: String
    /// Nil si está en marcha y no se deja medir.
    public let ramGib: Double?
    public var pid: Int32? = nil

    /// Desde aquí tiene el modelo cargado; por debajo es solo su puerta de entrada, en reposo.
    static let minimoGib = 0.5
    var ocupaMemoria: Bool { (ramGib ?? Self.minimoGib) >= Self.minimoGib }
}

/// Un servicio tal como lo declara el registro de motores.
struct FichaServicioBarra: Equatable {
    let id: String
    let nombre: String
    let puerto: Int?
    let socket: String?

    static func leer(_ registro: URL, home: URL) -> [FichaServicioBarra] {
        guard let motores = JSONBarra.leer(registro) as? [String: Any] else { return [] }
        return motores.keys.sorted().compactMap { clave in
            guard let ficha = motores[clave] as? [String: Any], JSONBarra.texto(ficha["gestion"]) == "servicio",
                  let modelo = ficha["modelo"] as? [String: Any], let id = JSONBarra.texto(modelo["id"]),
                  let servicio = ficha["servicio"] as? [String: Any] else { return nil }
            let puerto = JSONBarra.texto(servicio["url"]).flatMap(URL.init(string:))?.port
            let socket = JSONBarra.texto(servicio["socket"]).map {
                $0.hasPrefix("~/") ? home.appendingPathComponent(String($0.dropFirst(2))).path : $0
            }
            guard puerto != nil || socket != nil else { return nil }
            return FichaServicioBarra(id: id, nombre: JSONBarra.texto(modelo["nombre"]) ?? id, puerto: puerto, socket: socket)
        }
    }

    /// Los que están en marcha, con su memoria.
    static func enMarcha(_ fichas: [FichaServicioBarra], procesos: any ProcesosBarra) -> [ServicioBarra] {
        guard !fichas.isEmpty else { return [] }
        let porPuerto = procesos.pidsEnEscucha(Set(fichas.compactMap(\.puerto)))
        return fichas.compactMap { ficha in
            let pid = ficha.puerto.flatMap { porPuerto[$0] } ?? ficha.socket.flatMap(procesos.duenoDelSocket)
            guard let pid else { return nil }
            return ServicioBarra(id: ficha.id, nombre: ficha.nombre, ramGib: procesos.huellaConHijosGib(pid), pid: pid)
        }
    }
}

/// Los que ocupan memoria, bajo los modelos. No llevan botón: los enciende y los apaga quien los usa.
struct ServiciosBarraVista: View {
    let servicios: [ServicioBarra]
    let conMemoria: Bool

    var body: some View {
        let visibles = servicios.filter(\.ocupaMemoria)
        if !visibles.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                EtiquetaBarra(texto: FormatoNumeros.textoCatalogo("barra.servicios.titulo"))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                ForEach(visibles) { servicio in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(NombreModelo.presentable(servicio.nombre))
                            .font(DisenoBarra.lectura(11))
                            .foregroundStyle(DisenoBarra.texto)
                            .enteroBarra()
                        Spacer(minLength: 4)
                        if conMemoria {
                            Text(Self.memoria(servicio))
                                .font(DisenoBarra.mono(11))
                                .foregroundStyle(DisenoBarra.texto)
                                .monospacedDigit()
                                .fixedSize()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .help(FormatoNumeros.textoCatalogo("barra.servicios.ayuda"))
                }
            }
            .padding(.bottom, 6)
        }
    }

    static func memoria(_ servicio: ServicioBarra) -> String {
        servicio.ramGib.map { FormatoBarra.memoria($0) } ?? FormatoNumeros.textoCatalogo("formato.sinDato")
    }
}
