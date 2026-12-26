//
//  OfertaMotorEstudio.swift — lo que el Estudio dejó de poder hacer al desinstalar un motor
//
//  Solo aparece si ningún motor instalado cubre ese modo: entonces ofrece volver a instalar el que lo hacía.
//

import GestorModelosCore
import SwiftUI

/// Un motor desinstalado y los modos que solo él hacía.
struct OfertaMotor: Equatable, Identifiable {
    let motor: String
    let bytes: Int64?
    let modos: [ModoGeneracion]
    var id: String { motor }

    static func ofertas(_ modalidad: ModalidadEstudio, recursos: RespuestaRecursosGenerar?,
                        catalogo: [MotorCatalogo], hayTexto: Bool? = nil) -> [OfertaMotor] {
        guard let recursos else { return [] }
        let quitados = catalogo.filter { $0.desinstalado?.terminado == true && $0.instalable == true }
        if modalidad == .texto {
            guard ModalidadEstudio.disponibilidad(.texto, en: recursos, hayTexto: hayTexto) == .sinMotor else { return [] }
            return quitados.filter { ModalidadEstudio.motoresTexto.contains($0.id) }
                .map { OfertaMotor(motor: $0.id, bytes: $0.desinstalado?.bytes, modos: []) }
        }
        let plantillas = recursos.plantillas.filter { modalidad.tiposPublicados.contains($0.tipo) }
        let cubiertos = Set(plantillas.filter { recursos.motores[$0.motor]?.instalado == true }.map(\.modo))
        return quitados.compactMap { motor in
            var modos: [ModoGeneracion] = []
            for plantilla in plantillas where plantilla.motor == motor.id && !cubiertos.contains(plantilla.modo)
                && !modos.contains(plantilla.modo) { modos.append(plantilla.modo) }
            return modos.isEmpty ? nil : OfertaMotor(motor: motor.id, bytes: motor.desinstalado?.bytes, modos: modos)
        }
    }

    var texto: String {
        let nombre = PresentacionEvento.motorPresentado(motor) ?? motor
        guard !modos.isEmpty else { return TextosZona02d.t("espacio.falta-motor", nombre) }
        return TextosZona02d.t("espacio.falta-motor-para", nombre, TextosZona02d.lista(modos.map(VistaEstudio.tituloModo)))
    }
}

struct OfertaMotorEstudio: View {
    let modalidad: ModalidadEstudio
    let recursos: RespuestaRecursosGenerar?
    let alInstalar: () -> Void
    @Environment(AlmacenApp.self) private var app

    var body: some View {
        ForEach(OfertaMotor.ofertas(modalidad, recursos: recursos, catalogo: app.motoresCatalogo.valor?.motores ?? [],
                                     hayTexto: app.hayModelosDeTexto)) { oferta in
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
                Text(oferta.texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                BotonInstalarMotor(motor: oferta.motor, bytes: oferta.bytes) {
                    alInstalar()
                    Task { await app.cargarCatalogoMotores() }
                }
            }
        }
    }
}
