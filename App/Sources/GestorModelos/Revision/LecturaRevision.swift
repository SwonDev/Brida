//
//  LecturaRevision.swift — la cabecera de cada archivo que se lee, y lo que se dice del que no tiene líneas que enseñar
//
//  Sirven igual para un archivo solo y para todos seguidos: entonces la de arriba no se mueve y las demás van entre las líneas.
//

import GestorModelosCore
import SwiftUI

struct CabeceraArchivoRevision: View {
    enum Sitio { case sola, siempreArriba, entreLosDemas }

    static var alto: CGFloat { max(Estilo.objetivoTactilMin, Estilo.escalado(44)) }

    let almacen: AlmacenRevision
    let ruta: String
    let sitio: Sitio
    var buscar: (() -> Void)?

    /// El que atiende a las teclas. Con uno solo no hay que distinguirlo de ninguno.
    private var elegido: Bool { sitio == .sola || almacen.elegido == ruta }

    var body: some View {
        if let archivo = almacen.archivo(ruta) { cabecera(archivo) }
    }

    private func cabecera(_ archivo: ArchivoCambiado) -> some View {
        HStack(spacing: Estilo.espacioGrupo) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                nombre
                if let posicion = almacen.posicion(de: ruta) {
                    Text(TextosRevision.t("archivo.posicion", FormatoNumeros.entero(posicion), FormatoNumeros.entero(almacen.archivos.count)))
                        .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario).fixedSize()
                }
                if sitio != .sola { CuentaLineas(archivo: archivo) }
                if archivo.tipo != .cambiado, sitio == .sola || archivo.mas + archivo.menos > 0 {
                    Text(estado(archivo)).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: Estilo.espacioControl)
            if let buscar {
                Button(action: buscar) { IconoPixel(.buscar) }
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .keyboardShortcut("f", modifiers: .command)
                    .tooltipBrida(TextosRevision.t("buscar.ayuda"))
                    .accessibilityLabel(TextosRevision.t("buscar.boton"))
            }
            botonComentar
            if archivo.huella != nil { botonVisto(almacen.visto(archivo)) }
        }
        .padding(.horizontal, Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity)
        .frame(height: sitio == .sola ? nil : Self.alto)
        .frame(minHeight: Self.alto)
        .background(sitio == .sola ? Color.clear : Estilo.relleno)
        .background(Estilo.superficie)
        .overlay(alignment: .leading) {
            if sitio != .sola, elegido { Rectangle().fill(Estilo.acento).frame(width: 3).accessibilityHidden(true) }
        }
        .overlay(alignment: .top) { if sitio == .entreLosDemas { ReglaBrida() } }
        .overlay(alignment: .bottom) { ReglaBrida() }
        .accessibilityElement(children: .contain)
    }

    private var nombre: some View {
        let entera = PresentacionComentario.nombreVisible(ruta), carpeta = PresentacionComentario.nombreVisible(RutaRevision.carpeta(ruta))
        let suyo = Text(PresentacionComentario.nombreVisible(RutaRevision.nombre(ruta))).foregroundStyle(Estilo.texto)
        return Group {
            if sitio == .sola || carpeta.isEmpty { suyo } else { Text("\(Text(verbatim: carpeta + "/").foregroundStyle(Estilo.textoSecundario))\(suyo)") }
        }
        .font(Estilo.mono(13)).lineLimit(1).truncationMode(.middle)
        .tooltipBrida(entera)
        .accessibilityLabel(entera)
        .accessibilityAddTraits(.isHeader)
        .layoutPriority(1)
    }

    private func estado(_ archivo: ArchivoCambiado) -> String {
        guard let antes = archivo.rutaAntes else { return PresentacionArchivo.tipo(archivo.tipo) }
        return TextosRevision.t("archivo.antes", PresentacionComentario.nombreVisible(antes))
    }

    // MARK: Botones

    @ViewBuilder private var botonComentar: some View {
        if elegido {
            Button { almacen.comentar() } label: {
                HStack(spacing: Estilo.espacioGrupo) {
                    Text(rotuloComentar)
                    AtajoBotonBrida("C").foregroundStyle(Estilo.textoSecundario)
                }
            }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .disabled(!almacen.sePuedeComentar(ruta))
            .accessibilityLabel(rotuloComentar)
        } else {
            Button { almacen.comentar(archivo: ruta) } label: { IconoPixel(.asistente) }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .disabled(!almacen.sePuedeComentar(ruta))
                .tooltipBrida(TextosRevision.t("comentar.archivo"))
                .accessibilityLabel(TextosRevision.t("comentar.archivo"))
        }
    }

    private func botonVisto(_ visto: Bool) -> some View {
        Button { almacen.alternarVisto(ruta) } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(visto ? .casillaMarcada : .casillaVacia).foregroundStyle(visto ? Estilo.estadoActivo : Estilo.textoSecundario)
                Text(TextosRevision.t("visto"))
                // Siempre con su sitio: al pasar el teclado de un archivo a otro no se mueve nada.
                AtajoBotonBrida("V").foregroundStyle(Estilo.textoSecundario).opacity(elegido ? 1 : 0).accessibilityHidden(true)
            }
        }
        .buttonStyle(.bridaSecundario)
        .fixedSize()
        .tooltipBrida(TextosRevision.t("visto.ayuda"))
        .accessibilityLabel(TextosRevision.t("visto"))
        .accessibilityAddTraits(visto ? .isSelected : [])
    }

    /// Dice qué se va a comentar: lo señalado o el archivo.
    private var rotuloComentar: String {
        // En otro archivo, o fuera de la vista: el botón lleva a lo que se estaba escribiendo.
        if almacen.borrador != nil { return TextosRevision.t("comentar.seguir") }
        return switch almacen.senaladas.count {
        case 0: TextosRevision.t("comentar.archivo")
        case 1: TextosRevision.t("comentar.linea", FormatoNumeros.entero(almacen.senaladas[0].numero))
        case let cuantas: TextosRevision.t("comentar.lineas", FormatoNumeros.entero(cuantas))
        }
    }
}

/// La del archivo por el que se va leyendo. Aparte, para que pasar de uno a otro no vuelva a hacer la pantalla entera.
struct CabeceraSiempreArriba: View {
    let almacen: AlmacenRevision
    let buscar: () -> Void

    var body: some View {
        if let ruta = almacen.arriba { CabeceraArchivoRevision(almacen: almacen, ruta: ruta, sitio: .siempreArriba, buscar: buscar) }
    }
}

extension AlmacenRevision {
    /// Mientras no se sabe qué hay en él, no hay nada que comentar.
    func sePuedeComentar(_ ruta: String) -> Bool {
        switch detalle(de: ruta) {
        case .texto, .binario, .enorme, .repositorio: true
        case .nada, .cargando, .fallo: false
        }
    }
}

/// Lo que se ve de un archivo que no se enseña línea a línea, o que aún no ha llegado.
struct DetalleSinLineas: View {
    let almacen: AlmacenRevision
    let ruta: String
    /// Va entre los demás, y no solo en su pantalla.
    var entreLosDemas = false

    private var margen: CGFloat { entreLosDemas ? 0 : Estilo.espacioTarjeta }

    var body: some View {
        switch almacen.detalle(de: ruta) {
        case .nada:
            EmptyView()
        case .cargando:
            EstadoCargando(seccion: TextosRevision.t("leyendo.archivo"), forma: .lineas).padding(margen)
        case .texto:
            // Uno vacío no tiene líneas que enseñar, y no por eso ha cambiado de nombre.
            if let tipo = almacen.archivo(ruta)?.tipo, tipo == .nuevo || tipo == .borrado {
                aviso(TextosRevision.t("sin-lineas.vacio"), TextosRevision.t("sin-lineas.vacio-causa"))
            } else {
                aviso(TextosRevision.t("sin-lineas.titulo"), TextosRevision.t("sin-lineas.causa"))
            }
        case .repositorio(let antes, let ahora):
            aviso(TextosRevision.t("repositorio.titulo"), causaDeRepositorio(antes, ahora))
        case .enorme(let lineas):
            aviso(TextosRevision.t("enorme.titulo", FormatoNumeros.entero(lineas)), TextosRevision.t("enorme.causa")) {
                Button(TextosRevision.t("enorme.abrir")) { almacen.abrirEnorme(ruta) }.buttonStyle(.bridaPrimario)
            }
        case .binario(let archivo):
            conComentarios { BinarioRevision(archivo: archivo, entreLosDemas: entreLosDemas).id(archivo.ruta) }
        case .fallo(let causa, let detalle):
            EstadoSinDatos(titulo: TextosRevision.t("fallo.archivo"), causa: causa, esError: true,
                           accion: TextosRevision.t("reintentar"), detalle: detalle, refrescar: { almacen.reintentarArchivo(ruta) })
                .padding(margen)
        }
    }

    private func causaDeRepositorio(_ antes: String?, _ ahora: String?) -> String {
        switch (antes, ahora) {
        case (let antes?, let ahora?): TextosRevision.t("repositorio.cambia", antes, ahora)
        case (nil, let ahora?): TextosRevision.t("repositorio.nuevo", ahora)
        default: TextosRevision.t("repositorio.quitado")
        }
    }

    private func aviso<Accion: View>(_ titulo: String, _ causa: String,
                                     @ViewBuilder accion: () -> Accion = { EmptyView() }) -> some View {
        conComentarios {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                Text(titulo).font(entreLosDemas ? Estilo.tituloPanel : Estilo.encabezado).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
                Text(causa).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
                accion()
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(entreLosDemas ? 0 : Estilo.espacioSeccion)
            .frame(maxWidth: .infinity, maxHeight: entreLosDemas ? nil : .infinity, alignment: .topLeading)
        }
    }

    /// Sin líneas entre las que ponerlos, los comentarios del archivo van encima. Entre los demás ya tienen su fila.
    private func conComentarios<Contenido: View>(@ViewBuilder _ contenido: () -> Contenido) -> some View {
        // La versión cambia con cada comentario; las filas no se observan una a una.
        let filas = almacen.version >= 0 && !entreLosDemas ? almacen.filas : []
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(filas, id: \.clave) { fila in
                FilaPropiaRevision(fila: fila, ruta: ruta, almacen: almacen, sangria: Estilo.espacioSeccion)
            }
            contenido()
        }
    }
}
