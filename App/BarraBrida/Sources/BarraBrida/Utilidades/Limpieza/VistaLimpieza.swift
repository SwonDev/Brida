//
//  VistaLimpieza.swift — la lista de lo que sobra, por clases, con su total
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaLimpieza: View {
    let utilidad: UtilidadLimpieza
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let resultado = utilidad.resultado {
                ResultadoEspacioBarra(titulo: TextosLimpieza.t("limpieza.hecho", FormatoNumeros.bytes(resultado.bytes)), quedadas: resultado.quedadas,
                                      hayPapelera: !resultado.movidas.isEmpty)
            }
            switch utilidad.fase {
            case .sinMirar: inicio
            case let .buscando(hechos, de): buscando(hechos, de)
            case .moviendo: TextoVacioBarra(texto: TextosLimpieza.t("limpieza.estado.moviendo"))
            case .lista: lista
            }
            if utilidad.sinProteger { TextoFalloBarra(texto: TextosEspacio.t("espacio.sin-proteger")).padding(.horizontal, 16).padding(.vertical, 6) }
            if utilidad.ajustesPerdidos { TextoFalloBarra(texto: TextosLimpieza.t("limpieza.ajustes-perdidos")).padding(.horizontal, 16).padding(.vertical, 6) }
            if let nota = utilidad.nota { TextoFalloBarra(texto: nota).padding(.horizontal, 16).padding(.vertical, 6) }
        }
        .onChange(of: utilidad.fase) { almacen?.alCambiar() }
        .onChange(of: utilidad.sinProteger) { almacen?.alCambiar() }
    }

    // MARK: Antes

    private var inicio: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text(TextosLimpieza.t("limpieza.inicio")).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.textoCuerpo).enteroBarra()
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(TextosLimpieza.t("limpieza.buscar")) { utilidad.buscar() }.buttonStyle(EstiloBotonBarra(tipo: .primario)).aroFocoBarra().fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            proyectos
            if !utilidad.conTodo { AccesoTotalBarra(texto: TextosLimpieza.t("limpieza.sin-disco")) }
            if !utilidad.ajustes.excluidos.isEmpty {
                HStack(spacing: 8) {
                    Text(TextosLimpieza.t("limpieza.excluidos", utilidad.ajustes.excluidos.count)).font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                    Spacer(minLength: 8)
                    Button(TextosLimpieza.t("limpieza.excluidos.volver")) { utilidad.olvidarExcluidos() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .overlay(alignment: .top) { ReglaBarra() }
            }
        }
    }

    private var proyectos: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                EtiquetaBarra(texto: TextosLimpieza.t("limpieza.proyectos")).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(TextosLimpieza.t("limpieza.proyectos.anadir")) { elegirCarpeta() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().fixedSize()
            }
            if utilidad.proyectos.isEmpty {
                Text(TextosLimpieza.t("limpieza.proyectos.vacio")).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            }
            ForEach(utilidad.proyectos, id: \.self) { carpeta in
                HStack(spacing: 8) {
                    Text(carpetaLegible(carpeta, casa: utilidad.casa)).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                    Spacer(minLength: 8)
                    BotonIconoBarra(icono: .cerrar, titulo: TextosLimpieza.t("limpieza.proyectos.quitar", (carpeta as NSString).lastPathComponent), lado: 11) {
                        utilidad.quitarProyectos(carpeta)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    private func elegirCarpeta() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = TextosLimpieza.t("limpieza.proyectos.elegir")
        NSApp.activate()
        panel.begin { respuesta in
            MainActor.assumeIsolated { if respuesta == .OK { utilidad.anadirProyectos(panel.urls) } }
        }
    }

    // MARK: Buscando

    private func buscando(_ hechos: Int, _ de: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(de == 0 ? TextosLimpieza.t("limpieza.estado.buscando") : TextosLimpieza.t("limpieza.midiendo", hechos, de))
                    .font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).monospacedDigit().enteroBarra()
                Spacer(minLength: 8)
                Button(TextosZona02e.t("barra.comun.cancelar")) { utilidad.cancelar() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().fixedSize()
            }
            BarraCapacidad(fraccion: de == 0 ? 0 : Double(hechos) / Double(de), etiqueta: TextosLimpieza.t("limpieza.estado.buscando"))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    // MARK: La lista

    private var lista: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollConIndicadorBarra(altoMaximo: 420, alCambiarAlto: { almacen?.alCambiar() }) {
                if utilidad.hallazgos.isEmpty {
                    TextoVacioBarra(texto: TextosLimpieza.t("limpieza.vacio"), ayuda: TextosLimpieza.t("limpieza.vacio.ayuda"))
                }
                ForEach(utilidad.clases, id: \.self) { clase in
                    GrupoLimpieza(utilidad: utilidad, clase: clase)
                }
                if !utilidad.veDescargas {
                    HStack(spacing: 8) {
                        Text(TextosLimpieza.t("limpieza.descargas")).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(TextosLimpieza.t("limpieza.descargas.mirar")) { utilidad.mirarDescargas() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().fixedSize()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .overlay(alignment: .top) { ReglaBarra() }
                }
                HStack {
                    Button(TextosLimpieza.t("limpieza.buscar.otra-vez")) { utilidad.buscar() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().fixedSize()
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .overlay(alignment: .top) { ReglaBarra() }
            }
            if !utilidad.hallazgos.isEmpty {
                PieEleccionBarra(texto: utilidad.elegidos.isEmpty ? TextosLimpieza.t("limpieza.nada-elegido")
                                    : TextosLimpieza.t("limpieza.elegido", FormatoNumeros.bytes(utilidad.bytesElegidos), utilidad.elegidos.count),
                                 boton: TextosEspacio.t("espacio.mover"), activo: !utilidad.elegidos.isEmpty) { utilidad.pedirLimpiar() }
            }
        }
    }
}

private struct GrupoLimpieza: View {
    let utilidad: UtilidadLimpieza
    let clase: ClaseLimpieza

    var body: some View {
        let suyos = utilidad.de(clase), abierta = utilidad.abiertas.contains(clase), marcada = utilidad.marcada(clase)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                CasillaBarra(titulo: clase.nombre, activa: marcada == true, conTitulo: false) { utilidad.marcar(clase, marcada != true) }
                    .disabled(suyos.allSatisfy { $0.veto != nil })
                Button {
                    if abierta { utilidad.abiertas.remove(clase) } else { utilidad.abiertas.insert(clase) }
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(clase.nombre).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                            Text(subtitulo(suyos, marcada)).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
                        }
                        Spacer(minLength: 8)
                        TamanoBarra(bytes: suyos.reduce(0) { $0 + $1.bytes }, completa: suyos.allSatisfy(\.completa))
                        VistaIconoBarra(icono: abierta ? .bajar : .chevronDerecha, lado: 11, color: DisenoBarra.icono)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .aroFocoBarra()
                .accessibilityElement(children: .combine)
                .accessibilityValue(TextosLimpieza.t(abierta ? "limpieza.grupo.abierto" : "limpieza.grupo.cerrado"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            if abierta { ForEach(suyos) { fila($0) } }
        }
        .overlay(alignment: .top) { ReglaBarra() }
    }

    private func subtitulo(_ suyos: [HallazgoLimpieza], _ marcada: Bool?) -> String {
        marcada == nil ? TextosLimpieza.t("limpieza.grupo.algunas", suyos.count { utilidad.marcados.contains($0.id) }, suyos.count)
            : TextosLimpieza.t("limpieza.clase.\(clase.rawValue).ayuda")
    }

    private func fila(_ hallazgo: HallazgoLimpieza) -> some View {
        HStack(alignment: .center, spacing: 8) {
            CasillaBarra(titulo: hallazgo.titulo, activa: utilidad.marcados.contains(hallazgo.id), conTitulo: false) {
                utilidad.marcar(hallazgo, !utilidad.marcados.contains(hallazgo.id))
            }
            .disabled(hallazgo.veto != nil)
            .opacity(hallazgo.veto == nil ? 1 : 0.4)
            VStack(alignment: .leading, spacing: 1) {
                Text(hallazgo.titulo).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                Text(hallazgo.veto?.frase ?? hallazgo.explicacion(casa: utilidad.casa)).font(DisenoBarra.lectura(11))
                    .foregroundStyle(hallazgo.veto == nil ? DisenoBarra.textoSecundario : DisenoBarra.trabajando).enteroBarra()
            }
            .help(hallazgo.piezas.prefix(12).map { rutaCorta($0.ruta, casa: utilidad.casa) }.joined(separator: "\n"))
            Spacer(minLength: 4)
            TamanoBarra(bytes: hallazgo.bytes, completa: hallazgo.completa, atenuado: hallazgo.veto != nil)
            // Lo que no se rehace solo se puede mirar antes de decidir.
            if !clase.marcadaDeFabrica {
                BotonIconoBarra(icono: .enlaceExterno, titulo: TextosEspacio.t("espacio.finder"), lado: 13, color: DisenoBarra.icono) { utilidad.ensenar(hallazgo) }
            }
            BotonIconoBarra(icono: .oculto, titulo: TextosLimpieza.t("limpieza.excluir", hallazgo.titulo), lado: 13, color: DisenoBarra.icono) { utilidad.excluir(hallazgo) }
        }
        .padding(.leading, 28)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
    }
}

extension HallazgoLimpieza {
    var titulo: String {
        switch detalle {
        case .informes: TextosLimpieza.t("limpieza.informes")
        case .sesiones: TextosLimpieza.t("limpieza.sesiones", nombre)
        case .versionAnterior: TextosLimpieza.t("limpieza.versiones", nombre)
        case .appBorrada, .arranqueRoto: Self.nombreLegible(nombre)
        default: nombre
        }
    }

    /// De una app que ya no está solo queda su identificador: su última parte es lo más parecido a su nombre.
    static func nombreLegible(_ identificador: String) -> String {
        let ultima = identificador.split(separator: ".").last.map(String.init) ?? identificador
        return ultima.prefix(1).uppercased() + ultima.dropFirst()
    }

    func explicacion(casa: String) -> String {
        switch detalle {
        case .seRehace: TextosLimpieza.t("limpieza.detalle.rehace")
        case .seDescarga: TextosLimpieza.t("limpieza.detalle.descarga")
        case .seCompila: TextosLimpieza.t("limpieza.detalle.compila")
        case .registro: TextosLimpieza.t("limpieza.detalle.registro")
        case .informes: TextosLimpieza.t("limpieza.detalle.informes", piezas.count)
        case .versionAnterior: TextosLimpieza.t("limpieza.detalle.version")
        case .sesiones: TextosLimpieza.t("limpieza.detalle.sesiones", Int(BuscadorLimpieza.diasSesion))
        case .appBorrada: "\(nombre) · " + TextosLimpieza.t("limpieza.detalle.app-borrada", piezas.count)
        case .arranqueRoto: "\(nombre) · " + TextosLimpieza.t("limpieza.detalle.arranque")
        case let .proyecto(carpeta): conFecha(rutaCorta(carpeta, casa: casa))
        case let .instalador(carpeta): conFecha(rutaCorta(casa + "/" + carpeta, casa: casa))
        }
    }

    private func conFecha(_ donde: String) -> String {
        cambio.map { TextosLimpieza.t("limpieza.detalle.donde", donde, FormatoNumeros.dia($0)) } ?? donde
    }
}
