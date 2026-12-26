//
//  IndicadorActualizando.swift — procedencia de la instantánea
//
//  El indicador vive en la CABECERA de la sección, junto a «Actualizado…»,
//  dentro del flujo de la vista: no flota sobre los filtros, no se recorta
//  contra el borde y no empuja el contenido. No hay girador.
//

import GestorModelosCore
import SwiftUI

struct IndicadorCabecera: Equatable, Sendable {
    var desdeInstantanea: Bool
    var refrescando: Bool
    var hora: Date?

    /// Texto corto; la hora se muestra con el estilo de procedencia del sistema.
    var texto: String {
        if refrescando { return TextosZona02b.texto("zona02b.indicadoractualizandos24swift.001") }
        guard let hora else { return TextosZona02b.texto("zona02b.indicadoractualizandos24swift.002") }
        return TextosZona02b.texto("zona02b.indicadoractualizandos24swift.003", [FormatoNumeros.hora(hora)])
    }

    static func desde(_ estado: EstadoSeccionDatos<some Sendable>) -> Self {
        IndicadorCabecera(
            desdeInstantanea: estado.desdeInstantanea,
            refrescando: estado.refrescando,
            hora: estado.horaInstantanea)
    }
}

struct IndicadorInstantaneaCabecera: View {
    let dato: IndicadorCabecera

    var body: some View {
        Text(dato.texto)
            .font(Estilo.procedencia)
            .foregroundStyle(Estilo.textoSecundario)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(dato.texto)
            .allowsHitTesting(false)
    }
}

/// Ya se ha dicho arriba que no se pudo actualizar: el aviso de datos antiguos repetiría lo mismo con otro botón.
struct ClaveFalloDeLectura: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension EnvironmentValues {
    @Entry var falloDeLecturaDicho = false
}

/// Aviso visible cuando la lectura viva falló y siguen en pantalla los datos guardados.
struct AvisoInstantanea: View {
    let motivo: String
    let hora: Date?
    /// La Galería ya cita la hora de la instantánea en la cabecera, así que el
    /// aviso no la repite. Las demás secciones conservan la hora.
    var mostrarHoraEnAviso = true
    let refrescar: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.separacion) {
            IconoPixel(.desactualizado).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
            Text(texto)
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Estilo.espacioControl)
            Button(TextosZona02b.texto("zona02b.indicadoractualizandos24swift.004"), action: refrescar)
                .buttonStyle(.bridaSecundario)
        }
        .padding(.vertical, Estilo.espacioControl)
        .padding(.horizontal, Estilo.ficha.panel == .regla ? 0 : Estilo.espacioTarjeta)
        .cajaBrida()
        .accessibilityElement(children: .contain)
        .preference(key: ClaveFalloDeLectura.self, value: true)
    }

    static func textoAviso(motivo: String, hora: Date?, mostrarHoraEnAviso: Bool) -> String {
        guard mostrarHoraEnAviso else {
            return TextosZona02b.texto("zona02b.indicadoractualizando.sinhora", [motivo])
        }
        let cuando = hora.map { FormatoNumeros.hora($0) } ?? TextosZona02b.texto("zona02b.indicadoractualizandos24swift.005")
        return TextosZona02b.texto("zona02b.indicadoractualizandos24swift.006", [String(describing: (cuando)), String(describing: (motivo))])
    }

    private var texto: String {
        Self.textoAviso(motivo: motivo, hora: hora, mostrarHoraEnAviso: mostrarHoraEnAviso)
    }
}
