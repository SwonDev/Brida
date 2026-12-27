//
//  VistaLecturaX.swift — lo que X contesta a una búsqueda, un perfil o una conversación, sin guardarlo
//

import GestorModelosCore
import SwiftUI

struct VistaLecturaX: View {
    let modelo: ModeloX
    let descubridor: DescubridorX
    let alEntrar: () -> Void
    let alVerGuardada: (UUID) -> Void
    @FocusState private var foco: String?
    @State private var filaActiva: String?
    @Environment(\.desplazadorFocoFilas) private var desplazador

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            FlujoBrida(espacio: Estilo.espacioControl) {
                Button(TextosZona02e.t("x.descubrir.volver"), action: descubridor.volver).buttonStyle(.bridaSecundario)
                if let peticion = descubridor.busqueda.peticion {
                    Text(verbatim: Self.titulo(peticion)).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .lineLimit(1).truncationMode(.middle).frame(minHeight: Estilo.altoControl)
                }
            }
            contenido
        }
        .onExitCommand(perform: descubridor.volver)
    }

    @ViewBuilder
    private var contenido: some View {
        switch descubridor.busqueda {
        case .ninguna: EmptyView()
        case .leyendo:
            InsigniaBrida(TextosZona02e.t("x.completar.leyendo"), tono: .trabajando).frame(maxWidth: .infinity, minHeight: 200)
        case .fallo(_, .sinSesion):
            EstadoSinDatos(titulo: TextosZona02e.t("x.descubrir.entra"), causa: LectorX.Fallo.sinSesion.mensaje, esError: false,
                           accion: TextosZona02e.t("x.marcadores.entrar"), refrescar: alEntrar)
                .centrado()
        case let .fallo(_, fallo):
            EstadoSinDatos(titulo: TextosZona02e.t(fallo == .vacia ? "x.descubrir.sin-resultados" : "x.descubrir.no-se-leyo"), causa: fallo.mensaje,
                           esError: fallo != .vacia && fallo != .ocupado && fallo != .descanso, accion: TextosZona02e.t("x.descubrir.reintentar"),
                           refrescar: descubridor.reintentar)
                .centrado()
        case let .leida(peticion, lectura):
            if let perfil = lectura.perfil { cabeceraPerfil(perfil) }
            lista(peticion, lectura.publicaciones)
        }
    }

    static func titulo(_ peticion: PeticionX) -> String {
        switch peticion {
        case let .buscar(consulta, _): TextosZona02e.t("x.descubrir.en-x", consulta)
        case let .perfil(usuario), let .publicaciones(usuario): ModeloX.autor(usuario)
        case .hilo: TextosZona02e.t("x.descubrir.conversacion")
        }
    }

    private func cabeceraPerfil(_ perfil: PerfilX) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
            if let foto = perfil.foto {
                ImagenCivitai(url: foto, descripcion: perfil.nombre, compacta: true, seccion: "x")
                    .frame(width: 56, height: 56).clipShape(Circle()).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(verbatim: perfil.nombre.isEmpty ? perfil.usuario : perfil.nombre).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                if !perfil.biografia.isEmpty {
                    Text(verbatim: perfil.biografia).font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                        .frame(maxWidth: MedidasListaX.texto, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: [ModeloX.autor(perfil.usuario), perfil.seguidores.isEmpty ? nil : TextosZona02e.t("x.perfil.seguidores", perfil.seguidores),
                                perfil.siguiendo.isEmpty ? nil : TextosZona02e.t("x.perfil.siguiendo", perfil.siguiendo),
                                perfil.lugar.isEmpty ? nil : perfil.lugar].compactMap(\.self).joined(separator: " · "))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                if let enlace = perfil.enlace {
                    Button(enlace.host ?? enlace.absoluteString) { modelo.abrirEnlace(enlace) }.buttonStyle(.bridaSecundario)
                }
            }
        }
        .margenCaja(Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cajaBrida()
        .accessibilityElement(children: .contain)
    }

    private func lista(_ peticion: PeticionX, _ publicaciones: [PublicacionLeidaX]) -> some View {
        let orden = publicaciones.map(\.id), guardadas = modelo.identificadores
        return FilasRecicladas(publicaciones, id: \.id, altoEstimado: 120) { leida, sitio in
            fila(leida, orden, guardada: guardadas.contains(leida.id), despues: Self.despues(peticion, publicaciones, sitio))
        }
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("resultados-x")
    }

    /// En una conversación, guardar la primera guarda también lo que su autor escribió a continuación.
    static func despues(_ peticion: PeticionX, _ publicaciones: [PublicacionLeidaX], _ sitio: Int) -> [PublicacionX] {
        guard case let .hilo(id) = peticion, publicaciones[sitio].id == id else { return [] }
        return publicaciones[(sitio + 1)...].map(\.captura)
    }

    private func fila(_ leida: PublicacionLeidaX, _ orden: [String], guardada: Bool, despues: [PublicacionX]) -> some View {
        let publicacion = leida.captura
        return FilaDescubiertaX(id: leida.id, guardada: guardada, foco: $foco, acciones: acciones(publicacion),
                                etiqueta: [ModeloX.autor(publicacion.usuario), publicacion.texto].joined(separator: ". "),
                                alAbrir: { abrir(publicacion) }, alGuardar: { guardar(publicacion, guardada, despues) }, alMover: { direccion in
            let indices = Dictionary(orden.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { una, _ in una })
            return NavegacionFilasBrida.mover(direccion, desde: foco ?? filaActiva, ids: orden, indicesPorID: indices, columnas: 1,
                                              foco: $foco, activa: &filaActiva, desplazador: desplazador)
        }) {
            Text(verbatim: [ModeloX.autor(publicacion.usuario), publicacion.fecha.map { FormatoNumeros.fecha($0) }].compactMap(\.self).joined(separator: " · "))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
            if !publicacion.texto.isEmpty {
                Text(verbatim: publicacion.texto).font(Estilo.cuerpo).foregroundStyle(Estilo.texto).lineLimit(8).multilineTextAlignment(.leading)
            }
            if let cita = publicacion.cita {
                Text(verbatim: "\(ModeloX.autor(cita.usuario)): \(cita.texto)").font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .padding(.leading, Estilo.espacioGrupo)
                    .overlay(alignment: .leading) { Rectangle().fill(Estilo.lineaFuerte).frame(width: 2) }
            }
            if let imagen = publicacion.medios.first {
                ImagenCivitai(url: imagen, descripcion: TextosZona02e.t("x.miniatura"), compacta: true, seccion: "x")
                    .frame(width: 240, height: 136).clipShape(Estilo.forma(.control)).accessibilityHidden(true)
            }
            if let cifras = Self.cifras(leida.cifras) {
                Text(cifras).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit().lineLimit(1)
            }
        }
    }

    static func cifras(_ cifras: CifrasX) -> String? {
        let partes = [cifras.meGusta.map { ("x.cifras.me-gusta", $0) }, cifras.reposts.map { ("x.cifras.reposts", $0) },
                      cifras.respuestas.map { ("x.cifras.respuestas", $0) }, cifras.vistas.map { ("x.cifras.vistas", $0) }]
            .compactMap(\.self).filter { $0.1 > 0 }.map { TextosZona02e.t($0.0, FormatoNumeros.entero($0.1)) }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }

    private func abrir(_ publicacion: PublicacionX) {
        guard let peticion = PeticionX.hilo(de: publicacion.urlCanonica), peticion != descubridor.busqueda.peticion else {
            return Self.fuera(publicacion.urlCanonica, modelo)
        }
        descubridor.abrir(peticion)
    }

    private static func fuera(_ direccion: String, _ modelo: ModeloX) {
        if let url = URL(string: direccion) { modelo.abrirEnlace(url) }
    }

    private func guardar(_ publicacion: PublicacionX, _ guardada: Bool, _ despues: [PublicacionX]) {
        if guardada, let suya = modelo.elementos.first(where: { $0.publicaciones.contains { $0.identificador == publicacion.identificador } }) {
            return alVerGuardada(suya.id)
        }
        Task {
            await modelo.guardar(CapturaX(leida: publicacion, despues: despues))
            AnalizadorGuardadosX.compartido.solicitar()
        }
    }

    private func acciones(_ publicacion: PublicacionX) -> [AccionMenuBrida] {
        var acciones = [AccionMenuBrida(titulo: TextosZona02e.t("x.descubrir.ver-conversacion")) { abrir(publicacion) }]
        if let suyas = PeticionX.publicaciones(de: publicacion.usuario) {
            acciones.append(AccionMenuBrida(titulo: TextosZona02e.t("x.descubrir.ver-perfil", ModeloX.autor(publicacion.usuario))) { descubridor.abrir(suyas) })
        }
        acciones += [
            AccionMenuBrida(titulo: TextosZona02e.t("x.descubrir.abrir-en-x")) { Self.fuera(publicacion.urlCanonica, modelo) },
            AccionMenuBrida(titulo: TextosZona02e.t("x.recursos.copiar")) {
                modelo.copiar(publicacion.urlCanonica, dicho: TextosZona02e.t("x.recursos.copiado"))
            },
        ]
        acciones += publicacion.enlaces.filter { !$0.acortado }.prefix(4).enumerated().map { indice, enlace in
            AccionMenuBrida(titulo: TextosZona02e.t("x.ficha.abrir-direccion", enlace.url.absoluteString), abreGrupo: indice == 0) { modelo.abrirEnlace(enlace.url) }
        }
        return acciones
    }
}
