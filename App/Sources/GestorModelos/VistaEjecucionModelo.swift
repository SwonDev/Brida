//
//  VistaEjecucionModelo.swift — hoja para ejecutar un modelo que no tiene un motor propio
//
//  Cada entrada se recoge con el control de su tipo y el resultado se pinta según el suyo: texto,
//  etiquetas, regiones sobre la imagen, vector, imagen o audio. Si el repositorio trae código, la hoja
//  enseña los archivos y no ejecuta nada hasta que la persona lo permite.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct VistaEjecucionModelo: View {
    @Bindable var almacen: AlmacenEjecucionModelo
    @Environment(\.cerrarBrida) private var cerrar

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            if let modelo = almacen.modelo {
                cabecera(modelo)
                contenido(modelo)
            } else if let error = almacen.error {
                EstadoSinDatos(titulo: TextosZona02a.t("ejecucion.no-se-pudo-consultar"), causa: error, esError: true) {
                    Task { await almacen.cargar() }
                }
            } else {
                EstadoCargando(seccion: TextosZona02a.t("ejecucion.cargando"), forma: .lineas)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await almacen.cargar() }
        .onDisappear { almacen.dejarDeSeguir() }
        .accessibilityElement(children: .contain)
    }

    private func cabecera(_ modelo: ModeloEjecutable) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(modelo.nombre).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text([modelo.modalidad.map { PresentacionModalidad.titulo($0) }, modelo.motor?.nombre,
                  modelo.memoriaGib.map { TextosZona02a.t("ejecucion.memoria", FormatoNumeros.gib($0)) },
                  modelo.licencia.map { TextosZona02a.t("ejecucion.licencia", $0) }]
                .compactMap { $0 }.joined(separator: " · "))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func contenido(_ modelo: ModeloEjecutable) -> some View {
        if modelo.estado == .lista {
            formulario(modelo)
        } else {
            Text(modelo.motivo ?? TextosZona02a.t("ejecucion.no-disponible"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if let codigo = modelo.codigo, [.faltaAutorizacion, .cuarentena].contains(modelo.estado) {
                PermisoCodigoModelo(codigo: codigo, enCuarentena: modelo.estado == .cuarentena, ocupado: almacen.ocupado) { confirmacion in
                    Task { await almacen.autorizar(confirmacion) }
                }
            }
            avisoError
        }
    }

    // MARK: Entradas

    private func formulario(_ modelo: ModeloEjecutable) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            ForEach(modelo.entradas ?? []) { entrada in
                EntradaModeloVista(entrada: entrada, titulo: titulo(entrada, tarea: modelo.tarea),
                                   texto: texto(entrada.nombre), archivo: archivo(entrada.nombre))
            }
            .disabled(almacen.enMarcha)
            avisoError
            HStack(spacing: Estilo.espacioControl) {
                if modelo.codigo?.autorizado == true {
                    Button(TextosZona02a.t("ejecucion.retirar-permiso")) { Task { await almacen.revocar() } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.ocupado || almacen.enMarcha)
                        .tooltipBrida(TextosZona02a.t("ejecucion.retirar-permiso-ayuda"))
                }
                Spacer(minLength: 0)
                if almacen.enMarcha {
                    Button(TextosZona02a.t("comun.cancelar")) { Task { await almacen.cancelar() } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.ocupado)
                } else {
                    Button(TextosZona02a.t("ejecucion.ejecutar")) { Task { await almacen.ejecutar() } }
                        .buttonStyle(.bridaPrimario)
                        .disabled(!almacen.puedeEjecutar)
                }
            }
            if let trabajo = almacen.trabajo {
                ReglaBrida()
                TrabajoModeloVista(trabajo: trabajo, imagenEntrada: almacen.imagenEjecutada)
            }
        }
    }

    @ViewBuilder
    private var avisoError: some View {
        if let error = almacen.error {
            HStack(alignment: .top, spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func titulo(_ entrada: EntradaModelo, tarea: String?) -> String {
        switch entrada.nombre {
        case "texto" where tarea == "question-answering": TextosZona02a.t("ejecucion.entrada.pregunta")
        case "texto": TextosZona02a.t("ejecucion.entrada.texto")
        case "contexto": TextosZona02a.t("ejecucion.entrada.contexto")
        case "etiquetas": TextosZona02a.t("ejecucion.entrada.etiquetas")
        case "imagen": TextosZona02a.t("ejecucion.entrada.imagen")
        case "audio": TextosZona02a.t("ejecucion.entrada.audio")
        default: entrada.nombre
        }
    }

    private func texto(_ nombre: String) -> Binding<String> {
        Binding(get: { almacen.textos[nombre] ?? "" }, set: { almacen.textos[nombre] = $0 })
    }

    private func archivo(_ nombre: String) -> Binding<URL?> {
        Binding(get: { almacen.archivos[nombre] }, set: { almacen.archivos[nombre] = $0 })
    }
}

/// Una entrada con el control que corresponde a su tipo.
private struct EntradaModeloVista: View {
    let entrada: EntradaModelo
    let titulo: String
    @Binding var texto: String
    @Binding var archivo: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(titulo)
            switch entrada.tipo {
            case .texto:
                CampoTextoBrida(titulo, texto: $texto, lineas: 2...8)
            case .listaTextos:
                CampoTextoBrida(TextosZona02a.t("ejecucion.entrada.etiquetas-ayuda"), texto: $texto, lineas: 1...6)
            case .imagen, .audio:
                eleccion
                if let archivo {
                    if entrada.tipo == .imagen {
                        ImagenLocalCache(ruta: archivo.path, lado: 512, descripcion: archivo.lastPathComponent)
                            .frame(maxWidth: .infinity).frame(height: 180)
                    } else {
                        ReproductorOndaAudio(url: archivo, etiqueta: archivo.lastPathComponent).id(archivo)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var eleccion: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(TextosZona02a.t(archivo == nil ? "ejecucion.elegir-archivo" : "ejecucion.cambiar-archivo"), action: elegir)
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t("ejecucion.elegir-para", titulo))
            Text(archivo?.lastPathComponent
                 ?? TextosZona02a.t("ejecucion.maximo", FormatoNumeros.bytes(Int64(entrada.maximo))))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    private func elegir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = entrada.formatos.compactMap { UTType(mimeType: $0) }
        if panel.runModal() == .OK { archivo = panel.url }
    }
}

/// Los archivos que el modelo ejecutaría en este Mac y el botón que los permite o que levanta su cuarentena.
struct PermisoCodigoModelo: View {
    let codigo: CodigoModelo
    let enCuarentena: Bool
    let ocupado: Bool
    let permitir: (ConfirmacionHumana) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if enCuarentena { explicacion("ejecucion.cuarentena.explicacion") }
            if !codigo.archivos.isEmpty {
                explicacion("ejecucion.codigo.explicacion")
                EtiquetaBrida(TextosZona02a.t("ejecucion.codigo.archivos"))
                lista(codigo.archivos) { archivo in
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                        ruta(archivo.ruta)
                        Spacer(minLength: Estilo.espacioControl)
                        Text(FormatoNumeros.bytes(Int64(archivo.bytes)))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                    }
                    .tooltipBrida("SHA-256 \(archivo.sha256)")
                    .accessibilityElement(children: .combine)
                }
            }
            if !codigo.cerrados.isEmpty {
                EtiquetaBrida(TextosZona02a.t("ejecucion.codigo.cerrados"))
                explicacion("ejecucion.codigo.cerrados-explicacion")
                lista(codigo.cerrados) { ruta($0) }
            }
            HStack(spacing: Estilo.espacioControl) {
                if !codigo.archivos.isEmpty {
                    Button(TextosZona02a.t("ejecucion.codigo.ver")) {
                        let carpeta = URL(fileURLWithPath: codigo.carpeta, isDirectory: true)
                        NSWorkspace.shared.activateFileViewerSelecting(
                            (codigo.archivos.map(\.ruta) + codigo.cerrados).map { carpeta.appending(path: $0) })
                    }
                    .buttonStyle(.bridaSecundario)
                }
                Spacer(minLength: 0)
                Button(TextosZona02a.t(enCuarentena ? "ejecucion.cuarentena.levantar" : "ejecucion.codigo.permitir")) {
                    permitir(.trasClicExplicito(accion: AccionFirmableBrida.modeloAutorizarCodigo.rawValue,
                                                huella: codigo.huella))
                }
                .buttonStyle(.bridaPrimario)
                .disabled(ocupado)
            }
        }
    }

    private func explicacion(_ clave: String) -> some View {
        Text(TextosZona02a.t(clave)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func ruta(_ texto: String) -> some View {
        Text(texto).font(Estilo.mono(12)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lista<Elemento>(_ elementos: [Elemento], @ViewBuilder fila: @escaping (Elemento) -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(elementos.indices, id: \.self) { indice in
                if indice > 0 { ReglaBrida() }
                fila(elementos[indice]).padding(.vertical, Estilo.espacioControl)
            }
        }
    }
}

/// En qué va la ejecución y, al acabar, su resultado.
private struct TrabajoModeloVista: View {
    let trabajo: TrabajoModelo
    let imagenEntrada: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(spacing: Estilo.espacioControl) {
                insignia
                if let detalle {
                    Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if let resultado = trabajo.resultado {
                ResultadoModeloVista(resultado: resultado, imagenEntrada: imagenEntrada)
            }
        }
    }

    private var insignia: InsigniaBrida {
        switch trabajo.estado {
        case "completado": InsigniaBrida(TextosZona02a.t("ejecucion.estado.completada"), tono: .activo)
        case "fallido": InsigniaBrida(TextosZona02a.t("ejecucion.estado.fallida"), tono: .error)
        case "cancelado": InsigniaBrida(TextosZona02a.t("ejecucion.estado.cancelada"), tono: .neutro)
        default:
            InsigniaBrida(TextosZona02a.t(trabajo.fase == "ejecutando" ? "ejecucion.estado.ejecutando"
                                          : "ejecucion.estado.cargando"), tono: .trabajando)
        }
    }

    private var detalle: String? {
        if let mensaje = trabajo.mensaje { return mensaje }
        guard trabajo.estado == "completado", let segundos = trabajo.segundos else { return nil }
        let tiempo = FormatoNumeros.segundos(segundos)
        return [tiempo, trabajo.memoriaGib.map { TextosZona02a.t("ejecucion.memoria-usada", FormatoNumeros.gib($0)) },
                trabajo.dispositivo == "cpu" ? TextosZona02a.t("ejecucion.sin-gpu") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// El resultado pintado según su tipo.
struct ResultadoModeloVista: View {
    let resultado: ResultadoModelo
    let imagenEntrada: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            switch resultado {
            case let .texto(texto, _):
                Text(texto.isEmpty ? TextosZona02a.t("ejecucion.resultado.vacio") : texto)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                    .seleccionBrida()
                acciones(copiar: texto)
            case let .etiquetas(elementos):
                puntuaciones(elementos)
            case let .entidades(elementos):
                filas(elementos) { FilaClaveValor($0.etiqueta, $0.texto ?? "", anchoClave: 104) }
            case let .regiones(elementos):
                if let imagenEntrada {
                    RegionesSobreImagen(url: imagenEntrada, elementos: elementos)
                }
                puntuaciones(elementos)
            case let .vector(valores):
                FilaClaveValor(TextosZona02a.t("ejecucion.resultado.dimensiones"), "\(valores.count)")
                Text(valores.prefix(8).map { $0.formatted(.number.precision(.fractionLength(4)).locale(IdiomaApp.localeActiva)) }.joined(separator: "  ")
                     + (valores.count > 8 ? " …" : ""))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
                acciones(copiar: "[" + valores.map { "\($0)" }.joined(separator: ", ") + "]")
            case let .imagen(archivo, zonas):
                ImagenLocalCache(ruta: archivo, lado: 1024, descripcion: TextosZona02a.t("ejecucion.resultado.imagen"))
                    .frame(maxWidth: .infinity).frame(height: 280)
                filas(zonas) { zona in
                    HStack(spacing: Estilo.espacioControl) {
                        Rectangle().fill(Self.color(zona.color)).frame(width: 12, height: 12).accessibilityHidden(true)
                        Text(zona.etiqueta).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                        Spacer(minLength: 0)
                    }
                }
                acciones(archivo: archivo)
            case let .audio(archivo):
                let url = URL(fileURLWithPath: archivo)
                ReproductorOndaAudio(url: url).id(url)
                acciones(archivo: archivo)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func filas<Elemento>(_ elementos: [Elemento],
                                 @ViewBuilder fila: @escaping (Elemento) -> some View) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(elementos.indices, id: \.self) { fila(elementos[$0]) }
        }
    }

    @ViewBuilder
    private func puntuaciones(_ elementos: [ResultadoModelo.Elemento]) -> some View {
        if elementos.isEmpty {
            Text(TextosZona02a.t("ejecucion.resultado.vacio")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
        filas(elementos) { elemento in
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(elemento.etiqueta).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let puntuacion = elemento.puntuacion {
                        Text(puntuacion.formatted(.percent.precision(.fractionLength(1)).locale(IdiomaApp.localeActiva)))
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                    }
                }
                BarraCapacidad(fraccion: min(1, max(0, elemento.puntuacion ?? 0)), tinte: Estilo.acento, altura: 4)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func acciones(copiar texto: String) -> some View {
        BotonCopiarCivitai(texto: texto, etiqueta: TextosZona02c.t("registro.resultado").lowercased(),
                           titulo: TextosZona02a.t("comun.copiar"))
        .buttonStyle(.bridaSecundario)
        .disabled(texto.isEmpty)
    }

    private func acciones(archivo: String) -> some View {
        Button(TextosZona02a.t("ejecucion.resultado.mostrar")) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: archivo)])
        }
        .buttonStyle(.bridaSecundario)
    }

    /// `#rrggbb` de una zona segmentada: es el color con el que el backend la ha pintado en la imagen.
    static func color(_ hexadecimal: String) -> Color {
        let valor = UInt32(hexadecimal.dropFirst(), radix: 16) ?? 0
        return Color(red: Double(valor >> 16 & 0xFF) / 255, green: Double(valor >> 8 & 0xFF) / 255,
                     blue: Double(valor & 0xFF) / 255)
    }
}

/// La imagen elegida con un recuadro por objeto detectado.
private struct RegionesSobreImagen: View {
    let url: URL
    let elementos: [ResultadoModelo.Elemento]
    @State private var proporcion: CGFloat?

    var body: some View {
        ImagenLocalCache(ruta: url.path, lado: 1024, descripcion: url.lastPathComponent)
            .aspectRatio(proporcion ?? 1, contentMode: .fit)
            .overlay {
                if proporcion != nil {
                    GeometryReader { area in
                        ForEach(elementos.indices, id: \.self) { indice in
                            if let caja = elementos[indice].caja, caja.count == 4 {
                                Estilo.forma(.control).strokeBorder(Estilo.acento, lineWidth: 2)
                                    .frame(width: max(0, caja[2] - caja[0]) * area.size.width,
                                           height: max(0, caja[3] - caja[1]) * area.size.height)
                                    .offset(x: caja[0] * area.size.width, y: caja[1] * area.size.height)
                            }
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 280)
            .task(id: url) {
                let ruta = url
                proporcion = await Task.detached {
                    GaleriaGeneraciones.miniatura(ruta, lado: 256).map { CGFloat($0.width) / CGFloat(max(1, $0.height)) }
                }.value
            }
    }
}
