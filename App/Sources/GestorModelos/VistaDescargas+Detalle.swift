//
//  VistaDescargas+Detalle.swift — detalle por archivo
//
//  Pares clave–valor con reglas de 1 pt; el identificador del trabajo y los
//  datos de bajo nivel (trozo, huella) van plegados en «Procedencia».
//

import GestorModelosCore
import SwiftUI

struct InspectorDetalleTrabajo: View {
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?
    let descarga: Descarga
    var quitar: (() -> Void)?
    let cerrar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosZona02c.t("descargas.detalle-trabajo"))
                        .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    Text(ResolucionRelacionesFicha.tituloFichaDescarga(descarga))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                BotonFichaUniversal(
                    entidad: IdFichaUniversal(tipo: .descarga, referencia: descarga.id,
                                              titulo: ResolucionRelacionesFicha.tituloFichaDescarga(descarga)),
                    compacto: true)
                Button(action: cerrar) {
                    IconoPixel(.cerrar)
                }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02c.t("descargas.cerrar-detalle-tooltip"))
                .accessibilityLabel(TextosZona02c.t("descargas.cerrar-detalle-accesible"))
            }
            .padding(Estilo.espacioMargen)
            ReglaBrida()
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    DetalleTrabajo(descarga: descarga)
                    if quitar != nil { acciones }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Estilo.espacioMargen)
            }
            .barrasBrida()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("descargas.detalle-accesible", ResolucionRelacionesFicha.tituloFichaDescarga(descarga)))
    }

    private var acciones: some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            if PresentacionDescargas.esFallo(descarga.estado) {
                Button(TextosZona02c.t("avisos.arreglar-asistente")) {
                    almacen?.abrirReparacion(codigo: "descarga_fallida",
                                             instancia: IdentificadorInstanciaAsistente.descarga(id: descarga.id))
                }
                .accessibilityLabel(TextosZona02c.t("descargas.arreglar-asistente-accesible"))
            }
            if let quitar {
                Button(TextosZona02c.t("descargas.quitar"), action: quitar)
                    .tooltipBrida(TextosZona02c.t("descargas.quitar-ayuda"))
            }
        }
        .buttonStyle(.bridaSecundario)
    }
}

struct DetalleTrabajo: View {
    let descarga: Descarga

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaClaveValor(TextosZona02c.t("descargas.estado"), PresentacionDescargas.estado(descarga.estado), anchoClave: 120)
            FilaClaveValor(TextosZona02c.t("descargas.actualizado"), FormatoNumeros.fecha(texto: descarga.actualizado ?? descarga.creado), anchoClave: 120)
            if let mensaje = descarga.mensaje, !mensaje.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.informacion).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                    Text(mensaje).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02c.t("descargas.causa-accesible", mensaje))
            }
            if descarga.archivos.isEmpty {
                Text(TextosZona02c.t("descargas.sin-archivos"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                ForEach(descarga.archivos, id: \.nombre) { archivo in
                    ReglaBrida()
                    FilaArchivo(archivo: archivo)
                }
            }
            ReglaBrida()
            DesplegableBrida(TextosZona02c.t("descargas.procedencia")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FilaClaveValor(TextosZona02c.t("descargas.trabajo"), descarga.id, anchoClave: 120)
                    FilaClaveValor(TextosZona02c.t("descargas.origen"), descarga.ident ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 120)
                    ForEach(descarga.archivos, id: \.nombre) { archivo in
                        if let esperado = archivo.sha256Esperado {
                            FilaClaveValor(TextosZona02c.t("descargas.huella"), "\(String(esperado.prefix(12)))… \(archivo.nombre ?? "")", anchoClave: 120)
                        }
                        if let trozo = archivo.trozoBytes {
                            FilaClaveValor(TextosZona02c.t("descargas.trozo"), PresentacionCatalogo.tamano(trozo), anchoClave: 120)
                        }
                    }
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("descargas.detalle-por-archivo"))
    }
}

private struct FilaArchivo: View {
    let archivo: ArchivoDescarga

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(archivo.nombre ?? TextosZona02c.t("descargas.archivo-sin-nombre"))
                .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            FilaClaveValor(TextosZona02c.t("descargas.descargado"),
                           textoDescargado,
                           anchoClave: 120)
            FilaClaveValor(TextosZona02c.t("descargas.transferencia"), PresentacionDescargas.transferencia(archivo.transferencia), anchoClave: 120)
            FilaClaveValor(TextosZona02c.t("descargas.se-puede-reanudar"), archivo.reanudable ? TextosZona02c.t("descargas.si") : TextosZona02c.t("descargas.no"), anchoClave: 120)
            if PresentacionDescargas.reanudacionVerificada(archivo) {
                FilaClaveValor(TextosZona02c.t("descargas.reanudacion"), TextosZona02c.t("descargas.tramos-verificados"), anchoClave: 120)
                if let trozo = archivo.trozoBytes {
                    FilaClaveValor(TextosZona02c.t("descargas.tamano-tramo"), PresentacionCatalogo.tamano(trozo), anchoClave: 120)
                }
            }
            FilaClaveValor(TextosZona02c.t("descargas.integridad"), textoIntegridad, anchoClave: 120)
        }
        .accessibilityElement(children: .combine)
    }

    private var textoDescargado: String {
        guard let total = archivo.bytesTotal, total > 0 else { return TextosZona02c.t("descargas.tamano-no-informado") }
        return TextosZona02c.t("descargas.bytes-de", FormatoNumeros.bytes(min(archivo.bytesHechos, total)), FormatoNumeros.bytes(total))
    }

    private var textoIntegridad: String {
        guard archivo.sha256Esperado != nil else { return TextosZona02c.t("comun.sin-dato") }
        return archivo.sha256Verificado ? TextosZona02c.t("descargas.verificada") : TextosZona02c.t("descargas.pendiente-verificar")
    }
}
