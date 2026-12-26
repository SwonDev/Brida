//
//  LateralRevision.swift — lo que conviene mirar antes de aceptar, y lo que se ha comentado
//

import AppKit
import GestorModelosCore
import SwiftUI

struct LateralRevision: View {
    let almacen: AlmacenRevision
    /// Lo de la tarea, si es la de una.
    var delante: AnyView?
    @State private var copiado = false

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            delante
            if case .copia(let copia) = almacen.origen, let prueba = almacen.prueba {
                llevar(prueba, sinGuardar: copia.guardados.last?.sinGuardar ?? [])
                ReglaBrida()
            }
            if !almacen.sinUnirFueraDeLaLista.isEmpty {
                sinUnir(almacen.sinUnirFueraDeLaLista)
                ReglaBrida()
            }
            avisos
            ReglaBrida()
            comentarios
            ReglaBrida()
            teclas
        }
        .padding(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Al llevarla

    private func llevar(_ prueba: PruebaLlevar, sinGuardar: [String]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            titulo(TextosRevision.t("lateral.llevar"))
            frase(PresentacionLlevar.frase(prueba))
            if prueba.resultado != .lista {
                ForEach(prueba.archivos.prefix(Self.topeArchivos), id: \.ruta) { archivo in
                    VStack(alignment: .leading, spacing: 2) {
                        nombre(archivo.ruta)
                        if let motivo = archivo.motivo { frase(PresentacionLlevar.rechazo(motivo)) }
                    }
                }
                if prueba.archivos.count > Self.topeArchivos {
                    frase(TextosRevision.t("lateral.y-mas", FormatoNumeros.entero(prueba.archivos.count - Self.topeArchivos)))
                }
            }
            if !sinGuardar.isEmpty {
                frase(TextosRevision.t("lateral.sin-guardar", sinGuardar.map(PresentacionComentario.nombreVisible).joined(separator: ", ")),
                      color: Estilo.estadoTrabajando)
            }
        }
    }

    private static let topeArchivos = 6

    private func nombre(_ ruta: String) -> some View {
        Text(PresentacionComentario.nombreVisible(RutaRevision.nombre(ruta)))
            .font(Estilo.mono(12)).foregroundStyle(Estilo.texto).lineLimit(1).truncationMode(.middle)
            .tooltipBrida(PresentacionComentario.nombreVisible(ruta))
    }

    // MARK: Una unión a medias

    private func sinUnir(_ rutas: [String]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            titulo(TextosRevision.t("sin-unir.titulo"))
            frase(TextosRevision.t("sin-unir.causa"))
            ForEach(rutas.prefix(Self.topeArchivos), id: \.self) { ruta in nombre(ruta) }
            if rutas.count > Self.topeArchivos {
                frase(TextosRevision.t("lateral.y-mas", FormatoNumeros.entero(rutas.count - Self.topeArchivos)))
            }
        }
    }

    // MARK: Avisos

    private var avisos: some View {
        let motivos = MotivoRevision.reunir(almacen.conAvisos)
        return VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            titulo(TextosRevision.t("lateral.mira"))
            if almacen.cambios?.sinMirar == true { frase(TextosRevision.t("lateral.sin-mirar")) }
            if !motivos.isEmpty {
                ForEach(almacen.conAvisos) { archivo in aviso(archivo, motivos.filter { $0.archivo == archivo.ruta }) }
            } else if almacen.cambios?.sinMirar != true {
                frase(TextosRevision.t("lateral.nada"))
            }
            if almacen.archivos.contains(where: { $0.clase == .binario && $0.tipo != .borrado }) {
                frase(TextosRevision.t("lateral.no-texto"), color: Estilo.textoSecundario)
            }
        }
    }

    private func aviso(_ archivo: ArchivoCambiado, _ motivos: [MotivoRevision]) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                nombre(archivo.ruta)
            }
            ForEach(motivos) { motivo in
                frase(motivo.frase)
                Button(enlace(motivo)) {
                    almacen.ir(a: motivo.archivo, motivo.linea.map { SitioLinea(lado: .ahora, numero: $0) })
                }
                .buttonStyle(EnlaceRevision())
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func enlace(_ motivo: MotivoRevision) -> String {
        guard let linea = motivo.linea else { return TextosRevision.t("lateral.ver-archivo") }
        let numero = FormatoNumeros.entero(linea)
        return motivo.veces == 1 ? TextosRevision.t("lateral.ver-linea", numero)
            : TextosRevision.t("lateral.ver-lineas", numero, FormatoNumeros.entero(motivo.veces - 1))
    }

    // MARK: Comentarios

    private var comentarios: some View {
        let suyos = almacen.registro.comentarios
        return VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            titulo(TextosRevision.t("lateral.comentarios"))
            if let fallo = almacen.registro.fallo { frase(fallo, color: Estilo.estadoError) }
            if suyos.isEmpty {
                frase(TextosRevision.t(delante == nil ? "lateral.sin-comentarios" : "lateral.sin-comentarios.tarea"))
            } else {
                ForEach(suyos) { comentario in fila(comentario) }
                Button(copiado ? TextosRevision.t("lateral.copiados") : TextosRevision.t("lateral.copiar", FormatoNumeros.entero(suyos.count))) {
                    NSPasteboard.general.clearContents()
                    copiado = NSPasteboard.general.setString(almacen.comentariosEnTexto, forType: .string)
                }
                .buttonStyle(.bridaSecundario)
                .onChange(of: suyos) { copiado = false }
            }
        }
    }

    private func fila(_ comentario: ComentarioRevision) -> some View {
        let situacion = almacen.situaciones[comentario.id]
        let estaEnLaLista = almacen.archivos.contains { $0.ruta == comentario.archivo }
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            nombre(comentario.archivo)
            Text(comentario.texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).lineLimit(3)
            if estaEnLaLista {
                Button(almacen.lugar(de: comentario)) {
                    almacen.ir(a: comentario.archivo, destino(comentario, situacion))
                }
                .buttonStyle(EnlaceRevision())
            } else {
                // Ya no hay dónde ir: se dice, y se puede quitar desde aquí.
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    frase(situacion == .desaparecida || situacion == nil
                        ? TextosRevision.t("comentario.archivo-sin-cambios") : almacen.lugar(de: comentario))
                    Button(TextosRevision.t("borrar")) { almacen.registro.borrar(comentario.id) }.buttonStyle(EnlaceRevision())
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func destino(_ comentario: ComentarioRevision, _ situacion: SituacionComentario?) -> SitioLinea? {
        guard let lado = comentario.ancla?.lado else { return nil }
        return switch situacion {
        case .lineas(let desde, _): SitioLinea(lado: lado, numero: desde)
        case .cambiada(let cerca), .sinCambios(let cerca): SitioLinea(lado: lado, numero: cerca)
        default: nil
        }
    }

    // MARK: Teclas

    private var teclas: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            titulo(TextosRevision.t("teclas.titulo"))
            ForEach([("J K", "teclas.linea"), ("⇧J ⇧K", "teclas.varias"), ("N P", "teclas.archivo"), ("C", "teclas.comentar"),
                     ("V", "teclas.visto"), ("T", "teclas.seguidos"), ("Esc", "teclas.salir")], id: \.0) { tecla, clave in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(tecla).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                        .frame(width: Estilo.escalado(52), alignment: .leading)
                    frase(TextosRevision.t(clave))
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Piezas

    private func titulo(_ texto: String) -> some View {
        Text(texto).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).accessibilityAddTraits(.isHeader)
    }

    private func frase(_ texto: String, color: Color = Estilo.textoCuerpo) -> some View {
        Text(texto).font(Estilo.descripcion).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// Una acción escrita como enlace dentro de una columna de texto.
struct EnlaceRevision: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BotonConFocoBrida(configuration: configuration) { etiqueta, enfocado in
            Cuerpo(etiqueta: etiqueta.label, enfocado: enfocado)
        }
    }

    private struct Cuerpo<Etiqueta: View>: View {
        let etiqueta: Etiqueta
        let enfocado: Bool
        @State private var encima = false

        var body: some View {
            etiqueta
                .font(Estilo.descripcion)
                .foregroundStyle(Estilo.acento)
                .underline(encima)
                .multilineTextAlignment(.leading)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .anilloFocoBrida(enfocado, margen: -3)
                .onHover { encima = $0 }
        }
    }
}
