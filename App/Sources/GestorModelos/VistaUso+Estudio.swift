//
//  VistaUso+Estudio.swift — «Desglose del Estudio» en la vista Uso
//
//  Recuento por modalidad de las generaciones del Estudio con solo metadatos no
//  textuales: el listado se pide siempre con `textos: false`, así que ningún
//  prompt ni respuesta viaja a la app. Lo que el contrato no informa (bytes,
//  duración, modelo) se lee «Sin dato»; nunca se rellena con cero ni se estima.
//  La actividad del Estudio no es la de las peticiones de `uso`: el desglose se
//  lee también cuando el uso del rango está vacío.
//

import Foundation
import GestorModelosCore
import Observation
import SwiftUI

// Las cinco modalidades del Estudio son las de `AlmacenEstudio` (imagen, vídeo,
// voz, música, 3D); aquí solo se mapean los tipos que publica `generaciones`.

/// Una fila del desglose: recuento, modelos empleados y métricas agregadas.
/// Las métricas solo cubren los elementos que las informan; sin ninguna,
/// «Sin dato» (nunca cero).
struct FilaDesgloseEstudio: Identifiable, Sendable, Equatable {
    let modalidad: ModalidadEstudio?
    let recuento: Int
    let modelos: [String]
    let bytes: Int?
    let duracionS: Double?

    var id: String { modalidad?.rawValue ?? "otros" }
    var titulo: String { modalidad?.titulo ?? TextosZona02d.t("uso.estudio.otros") }
    var icono: IconoBrida { modalidad?.icono ?? .modeloGenerico }

    /// Los modelos por su nombre. Dos precisiones del mismo salen una vez.
    var nombresModelos: [String] {
        var vistos = Set<String>()
        return modelos.compactMap { TextosGaleria.nombreLegible(modeloId: $0, incluirPrecision: false) }.filter { vistos.insert($0).inserted }
    }

    var textoModelos: String {
        nombresModelos.isEmpty ? TextosZona02d.t("comun.sin-dato") : TextosZona02d.lista(nombresModelos)
    }

    var textoTamaño: String {
        guard let bytes else { return TextosZona02d.t("comun.sin-dato") }
        return FormatoNumeros.bytes(bytes)
    }

    var textoDuración: String {
        guard let duracionS else { return TextosZona02d.t("comun.sin-dato") }
        return FormatoNumeros.duracion(duracionS.rounded())
    }
}

/// Cálculo puro del desglose: las pruebas no necesitan SwiftUI.
enum DesgloseEstudioDatos {
    /// Filas de las ocho modalidades en orden fijo y, solo si el servicio
    /// publica ese tipo, una fila «Otros»: los conteos tienen que sumar.
    static func filas(_ elementos: [ElementoGaleria], modelo: String = "", motor: String = "",
                      modalidad: ModalidadBrida? = nil) -> [FilaDesgloseEstudio] {
        let filtrados = elementos.filter { elemento in
            if !modelo.isEmpty, elemento.modelo?.id != modelo { return false }
            if !motor.isEmpty, elemento.motorId != motor { return false }
            if let modalidad, modalidadDe(elemento.tipo).map { modalidadBrida($0) } != modalidad { return false }
            return true
        }
        var resultado = ModalidadEstudio.allCases.map { fila(of: $0, en: filtrados) }
        // Los tipos que el contrato no mapea («otros») solo aparecen si constan:
        // ocultarlos rompería la suma de los conteos.
        let sinMapear = filtrados.filter { modalidadDe($0.tipo) == nil }
        if !sinMapear.isEmpty {
            resultado.append(fila(desconocidos: sinMapear))
        }
        return resultado
    }

    /// Desde y hasta del rango en el formato que filtra el contrato (`fecha`
    /// es `AAAA-MM-DD`): el mismo rango que lee el resto de la sección Uso.
    static func rango(dias: Int, ahora: Date, calendario: Calendar = .current) -> (desde: String?, hasta: String?) {
        let jornadas = UsoDatos.diasDelRango(dias, ahora: ahora, calendario: calendario)
        return (jornadas.first, jornadas.last)
    }

    static var motivoVacio: String { TextosZona02d.t("uso.estudio.motivo-vacio") }
    /// La modalidad del Estudio que sirve un tipo publicado por `generaciones`;
    /// `nil` para los que el Estudio no mapea («otros»).
    static func modalidadDe(_ tipo: String) -> ModalidadEstudio? {
        guard let publicado = TipoGeneracion(rawValue: tipo) else { return nil }
        return ModalidadEstudio.allCases.first { $0.tiposPublicados.contains(publicado) }
    }

    /// La modalidad de la presentación de Uso que corresponde a una modalidad
    /// del Estudio: el filtro de la sección usa `ModalidadBrida`.
    private static func modalidadBrida(_ modalidad: ModalidadEstudio) -> ModalidadBrida {
        switch modalidad {
        case .imagen: return .imagen
        case .video: return .video
        case .voz: return .audioVoz
        case .musica: return .musica
        case .audio: return .audioVoz
        case .texto: return .texto
        case .sfx: return .sfx
        case .tresD: return .tresD
        }
    }

    private static func fila(of modalidad: ModalidadEstudio, en elementos: [ElementoGaleria]) -> FilaDesgloseEstudio {
        fila(con: elementos.filter { modalidadDe($0.tipo) == modalidad }, modalidad: modalidad)
    }

    private static func fila(desconocidos: [ElementoGaleria]) -> FilaDesgloseEstudio {
        fila(con: desconocidos, modalidad: nil)
    }

    private static func fila(con elementos: [ElementoGaleria], modalidad: ModalidadEstudio?) -> FilaDesgloseEstudio {
        FilaDesgloseEstudio(
            modalidad: modalidad,
            recuento: elementos.count,
            modelos: Set(elementos.compactMap(\.modelo?.id)).sorted(),
            bytes: sumaBytes(elementos),
            duracionS: sumaDuraciones(elementos))
    }

    /// La suma solo cubre los elementos que informan la métrica; sin ninguno, «Sin dato».
    private static func sumaBytes(_ elementos: [ElementoGaleria]) -> Int? {
        let conBytes = elementos.compactMap(\.bytes)
        return conBytes.isEmpty ? nil : conBytes.reduce(0, +)
    }

    private static func sumaDuraciones(_ elementos: [ElementoGaleria]) -> Double? {
        let conDuracion = elementos.compactMap(\.duracionS)
        return conDuracion.isEmpty ? nil : conDuracion.reduce(0, +)
    }
}

enum FaseDesgloseEstudio: Sendable, Equatable {
    case inicial
    case cargando
    case listo
    case vacio
    case error(String)
}

/// Carga del desglose: solo metadatos de `generaciones` (`textos: false`
/// siempre). Vive en la vista, junto a `AlmacenServicios`: el Estudio se lee
/// al abrir Uso y al cambiar el rango; nunca se escribe nada.
@Observable
@MainActor
final class DesgloseEstudioCarga {
    private let cliente: BackendCliente

    /// Páginas de 200 (el máximo del contrato); el tope evita un bucle sin fin
    /// y, si se alcanza, se declara el truncado en vez de fingir cobertura total.
    static let limitePagina = 200
    static let maximoPaginas = 25

    private(set) var fase: FaseDesgloseEstudio = .inicial
    private(set) var elementos: [ElementoGaleria] = []
    private(set) var truncado = false
    /// Rango al que corresponde lo leído: solo se conserva a la vista si se pide el mismo.
    @ObservationIgnored private var diasLeidos: Int?

    init(cliente: BackendCliente = BackendCliente()) {
        self.cliente = cliente
    }

    func cargar(dias: Int, ahora: Date, calendario: Calendar = .current) async {
        if diasLeidos != dias { fase = .cargando }
        let rango = DesgloseEstudioDatos.rango(dias: dias, ahora: ahora, calendario: calendario)
        do {
            var acumulado: [ElementoGaleria] = []
            var cursor: String?
            var paginas = 0
            var recortado = false
            while true {
                let respuesta = try await cliente.generacionesListar(
                    ambito: "galeria",
                    desde: rango.desde,
                    hasta: rango.hasta,
                    limite: Self.limitePagina,
                    cursor: cursor,
                    textos: false)
                if let error = respuesta.error {
                    throw ErrorBackend.datosNoValidos(error.mensaje)
                }
                acumulado.append(contentsOf: respuesta.elementos)
                guard let siguiente = respuesta.siguienteCursor, paginas < Self.maximoPaginas else {
                    recortado = respuesta.siguienteCursor != nil
                    break
                }
                cursor = siguiente
                paginas += 1
            }
            elementos = acumulado
            truncado = recortado
            diasLeidos = dias
            fase = acumulado.isEmpty ? .vacio : .listo
        } catch {
            fase = .error(TextosZona02d.t("uso.estudio.error", "\(AlmacenApp.texto(error))"))
        }
    }
}

/// Panel «Desglose del Estudio» de la vista Uso: recuento por modalidad,
/// modelos empleados y métricas agregadas del rango elegido.
struct DesgloseEstudioVista: View {
    let carga: DesgloseEstudioCarga
    let dias: Int
    let ahora: Date
    let filtroModelo: String
    let filtroMotor: String
    let filtroModalidad: ModalidadBrida?
    /// Acción de reintento tras un fallo de lectura.
    let reintentar: () async -> Void

    private var filas: [FilaDesgloseEstudio] {
        DesgloseEstudioDatos.filas(carga.elementos, modelo: filtroModelo, motor: filtroMotor,
                                   modalidad: filtroModalidad)
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02d.t("uso.estudio.desglose"),
                   detalle: UsoDatos.textoRango(dias, ahora: ahora),
                   nota: carga.truncado
                       ? TextosZona02d.t("uso.estudio.truncado")
                       : nil) {
            switch carga.fase {
            case .inicial, .cargando:
                Text(TextosZona02d.t("uso.estudio.leyendo"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
            case let .error(mensaje):
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    Text(mensaje)
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(TextosZona02d.t("comun.reintentar")) { Task { await reintentar() } }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02d.t("uso.estudio.reintentar-accesible"))
                }
            case .vacio:
                Text(DesgloseEstudioDatos.motivoVacio)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            case .listo:
                let filas = filas, conAlgo = filas.filter { $0.recuento > 0 }, sinNada = filas.filter { $0.recuento == 0 }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(conAlgo.enumerated()), id: \.element.id) { indice, fila in
                        if indice > 0 {
                            ReglaBrida()
                        }
                        FilaDesgloseEstudioVista(fila: fila)
                    }
                    if !sinNada.isEmpty {
                        if !conAlgo.isEmpty { ReglaBrida() }
                        // Lo que no se ha usado cabe en una línea: cuatro filas a cero no dicen nada más.
                        Text(TextosZona02d.t("uso.estudio.sin-nada", TextosZona02d.lista(sinNada.map { $0.modalidad?.tituloEnFrase ?? $0.titulo.lowercased() })))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, conAlgo.isEmpty ? 0 : Estilo.espacioControl)
                    }
                }
            }
        }
    }
}

private struct FilaDesgloseEstudioVista: View {
    let fila: FilaDesgloseEstudio

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            IconoPixel(fila.icono)
                .foregroundStyle(Estilo.iconoTerciario)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(fila.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                Text(fila.textoModelos)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .tooltipBrida(fila.modelos.isEmpty ? nil : fila.modelos.joined(separator: "\n"))
            }
            Spacer(minLength: Estilo.espacioControl)
            VStack(alignment: .trailing, spacing: 2) {
                Text(TextosZona02d.cantidad(fila.recuento, uno: "uso.fila-generacion-uno", varios: "uso.fila-generacion-otros"))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                Text(TextosZona02d.t("comun.formato-dos-partes", fila.textoDuración, fila.textoTamaño))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            .monospacedDigit()
            .fixedSize()
        }
        .padding(.vertical, Estilo.espacioControl)
        .accessibilityElement(children: .combine)
    }
}
