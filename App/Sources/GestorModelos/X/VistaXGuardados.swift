//
//  VistaXGuardados.swift — lo guardado de X por temas o por colecciones
//
//  Cada fila enseña la imagen de la publicación, qué cuenta, qué nombra y de dónde salió. Abre su ficha
//  debajo (clic o Intro); las flechas recorren la lista en el orden en que se ve y Escape cierra la ficha
//  devolviendo el foco a su fila, con el mismo mecanismo de teclado que Descargas.
//

import GestorModelosCore
import SwiftUI

/// Medidas de la lista. Las filas y el esqueleto de carga (`EsqueletosBrida`) usan las mismas para no saltar.
enum MedidasListaX {
    /// Ancho máximo: el texto se lee como línea y «Quitar» queda cerca.
    static let ancho: CGFloat = 1100
    static let miniatura = CGSize(width: 96, height: 64)
    static let lateral: CGFloat = 80
}

struct VistaXGuardados: View {
    let modelo: ModeloX
    let analizador: AnalizadorGuardadosX
    /// Lleva al navegador de X para empezar a guardar.
    let alAbrirNavegador: () -> Void

    /// Publicación cuyo «Quitar» espera confirmación. Una sola para toda la lista.
    @State private var pendienteQuitar: ElementoX?
    /// Foco de teclado de la lista: el id de la fila enfocada (mismo patrón que Descargas).
    @FocusState private var focoFila: String?
    /// Última fila a la que el foco se ordenó; las flechas parten de ella en listas perezosas.
    @State private var filaActiva: String?
    @Environment(\.desplazadorFocoFilas) private var desplazadorFoco
    @Environment(EstadoSecciones.self) private var secciones

    var body: some View {
        switch modelo.fase {
        case .cargando:
            EstadoCargando(seccion: TextosZona02d.t("x.guardados.cargando"))
        case let .error(causa):
            EstadoSinDatos(titulo: TextosZona02d.t("x.guardados.error"), causa: causa, esError: true) {
                Task { await modelo.cargar() }
            }
            .centrado()
        case .vacio:
            EstadoSinDatos(
                titulo: TextosZona02d.t("x.guardados.vacio-titulo"),
                causa: TextosZona02d.t("x.guardados.vacio-causa"),
                esError: false,
                accion: TextosZona02d.t("x.guardados.abrir-navegador"),
                refrescar: alAbrirNavegador
            )
            .centrado()
        case .listo:
            if modelo.filtrados.isEmpty {
                EstadoSinDatos(
                    titulo: TextosZona02d.t("x.guardados.sin-coincidencias-titulo"),
                    causa: TextosZona02d.t("x.guardados.sin-coincidencias-causa"),
                    esError: false
                )
                .centrado()
            } else {
                lista
            }
        }
    }

    /// Los títulos de grupo y las publicaciones, en el orden en que se leen.
    private enum Renglon {
        case grupo(ModeloX.Grupo)
        case publicacion(ElementoX)

        var id: String {
            switch self {
            case let .grupo(grupo): "grupo-\(grupo.id)"
            case let .publicacion(elemento): elemento.id.uuidString
            }
        }
    }

    private var lista: some View {
        VStack(alignment: .leading, spacing: 0) {
            avisoPendientes
            FilasRecicladas(modelo.grupos.flatMap { [.grupo($0)] + $0.elementos.map(Renglon.publicacion) },
                            id: \.id, altoEstimado: 75) { renglon, _ in
                switch renglon {
                case let .grupo(grupo):
                    cabecera(grupo)
                case let .publicacion(elemento):
                    VStack(alignment: .leading, spacing: 0) {
                        fila(elemento)
                        if pendienteQuitar?.id == elemento.id { confirmacionQuitar(elemento) }
                        if modelo.seleccionado == elemento.id { ficha(elemento).id(elemento.id) }
                        ReglaBrida()
                    }
                }
            }
        }
        .frame(maxWidth: MedidasListaX.ancho, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lista-guardados-x")
        .focusSection()
        // Los escenarios de captura se aplican cuando la lista ya tiene sus elementos
        // (la carga y la semilla terminan antes de que la lista aparezca).
        .task(id: modelo.elementos.count) {
            aplicarEscenariosCaptura()
            enfocarFilaDeCapturaSiProcede()
            aplicarFocoCierreDeCaptura()
        }
        // Al volver de un modelo, la publicación de la que se salió queda a la vista.
        .onChange(of: modelo.seleccionado, initial: true) { _, elegida in
            guard let elegida else { return }
            Task { @MainActor in
                await Task.yield()
                desplazadorFoco?.desplazar(elegida.uuidString, a: .top)
            }
        }
    }

    private func cabecera(_ grupo: ModeloX.Grupo) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(grupo.titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                Text(FormatoNumeros.entero(grupo.elementos.count))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
            }
            ReglaBrida()
        }
        .padding(.top, Estilo.espacioSeccion)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// Por qué hay publicaciones sin leer, dicho una vez para todas.
    @ViewBuilder
    private var avisoPendientes: some View {
        if modelo.pendientes > 0, let espera = analizador.espera {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                Text(Self.aviso(espera, pendientes: modelo.pendientes))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if espera != .ocupado {
                    Button(TextosZona02e.t("x.pendientes.elegir-modelo")) {
                        if let inventario = Seccion.todasPorId["inventario"] { secciones.seleccionar(inventario) }
                    }
                    .buttonStyle(.bridaSecundario)
                }
            }
            .bandaBrida(margen: 0)
        }
    }

    private static func aviso(_ espera: AnalizadorGuardadosX.Espera, pendientes: Int) -> String {
        let cuantas = FormatoNumeros.entero(pendientes)
        return switch espera {
        case .sinModelo: TextosZona02e.t("x.pendientes.sin-modelo", cuantas)
        case .ocupado: TextosZona02e.t("x.pendientes.ocupado", cuantas)
        case .averiado: TextosZona02e.t("x.pendientes.averiado", cuantas)
        }
    }

    // MARK: - Fila

    /// La fila es un botón (como en Descargas): una parada de Tab, con el aro, las flechas y Return/Escape de
    /// `NavegacionTecladoFilas`. «Quitar» va en una capa fuera de la etiqueta: ningún botón queda dentro de otro.
    private func fila(_ elemento: ElementoX) -> some View {
        Button {
            alternar(elemento)
        } label: {
            HStack(alignment: .top, spacing: Estilo.espacioTarjeta) {
                miniatura(elemento)
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(Self.titular(elemento))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.texto).lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let nombradas = Self.nombradas(elemento) {
                        Text(nombradas).font(Estilo.procedencia).foregroundStyle(Estilo.textoCuerpo)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    Text(Self.procedencia(elemento))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).lineLimit(1)
                    if let insignia = PresentacionMarcadorX.insigniaEnLista(elemento, analizando: analizador.analizando) {
                        InsigniaBrida(insignia.texto, tono: insignia.tono)
                    }
                }
                // «Quitar» vive en la capa de la fila, fuera de esta etiqueta.
                Color.clear.frame(width: MedidasListaX.lateral, height: Estilo.altoControl)
            }
            .padding(.vertical, Estilo.espacioGrupo)
            .padding(.horizontal, Estilo.espacioControl)
            .fondoDeFila(modelo.seleccionado == elemento.id)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(FocoBotonFilaBrida(foco: $focoFila, fila: elemento.id.uuidString,
                                     abrir: { abrir(elemento) }, volver: cerrarFicha, mover: moverFoco))
        .overlay(alignment: .topTrailing) {
            EnDosTiempos {
                Button(TextosZona02d.t("comun.quitar")) { pendienteQuitar = elemento }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(ModeloX.frase("quitar-accesible", autor: elemento.raiz.usuario) {
                        TextosZona02d.t("x.guardados.quitar-accesible", $0)
                    })
            }
                .padding(.trailing, Estilo.espacioControl)
                .padding(.top, Estilo.espacioGrupo)
        }
        .anilloFocoFilaBrida(id: elemento.id.uuidString, foco: $focoFila)
        .accessibilityIdentifier("fila-guardado-x")
        .accessibilityLabel(etiquetaFila(elemento))
        .accessibilityAddTraits(modelo.seleccionado == elemento.id ? [.isSelected] : [])
        .accessibilityActions {
            Button(TextosBrida.texto("x.guardados.ver-ficha", respaldo: "Ver ficha"), action: { abrir(elemento) })
        }
    }

    /// Solo si la publicación trae imagen: un hueco vacío no dice nada.
    @ViewBuilder
    private func miniatura(_ elemento: ElementoX) -> some View {
        if let url = elemento.miniatura {
            ImagenCivitai(url: url, descripcion: TextosZona02e.t("x.miniatura"), compacta: true, seccion: "x")
                .id(url)
                .frame(width: MedidasListaX.miniatura.width, height: MedidasListaX.miniatura.height)
                .accessibilityHidden(true)
        }
    }

    /// Qué cuenta: el resumen o, mientras no lo hay, lo que escribió su autor.
    static func titular(_ elemento: ElementoX) -> String {
        if let resumen = elemento.marcador?.resumen { return resumen }
        let texto = elemento.raiz.texto.trimmingCharacters(in: .whitespacesAndNewlines)
        return texto.isEmpty ? TextosZona02e.t("x.solo-enlace") : texto
    }

    static func nombradas(_ elemento: ElementoX) -> String? {
        let nombres = (elemento.marcador?.entidades ?? []).map(\.nombre)
        return nombres.isEmpty ? nil : nombres.joined(separator: " · ")
    }

    static func procedencia(_ elemento: ElementoX) -> String {
        var partes = [ModeloX.autor(elemento.raiz.usuario), FormatoNumeros.fecha(elemento.procedencia.capturadaEn),
                      PresentacionMarcadorX.etiquetaOrigen(elemento.procedencia.origen)]
        if !elemento.respuestas.isEmpty {
            partes.append(FormatoNumeros.plural(1 + elemento.respuestas.count, TextosZona02e.t("x.mensaje-uno"), TextosZona02e.t("x.mensaje-otros")))
        }
        return partes.joined(separator: " · ")
    }

    private func etiquetaFila(_ elemento: ElementoX) -> String {
        let guardada = FormatoNumeros.fecha(elemento.procedencia.capturadaEn)
        let estado = PresentacionMarcadorX.insignia(elemento).texto
        let quien = URLCanonicaX.esSinUsuario(elemento.raiz.usuario)
            ? TextosZona02e.t("x.sin-autor.etiqueta-fila", guardada, estado)
            : TextosBrida.texto("x.guardados.etiqueta-fila",
                                respaldo: "Publicación de @%@, guardada el %@. Estado: %@. Intro abre la ficha.",
                                argumentos: [elemento.raiz.usuario, guardada, estado])
        return "\(Self.titular(elemento)). \(quien)"
    }

    // MARK: - Ficha y foco

    private func ficha(_ elemento: ElementoX) -> some View {
        VistaFichaMarcadorX(elemento: elemento, modelo: modelo, analizador: analizador, alCerrar: cerrarFicha)
    }

    private func abrir(_ elemento: ElementoX) {
        modelo.seleccionar(elemento.id)
        filaActiva = elemento.id.uuidString
    }

    private func alternar(_ elemento: ElementoX) {
        if modelo.seleccionado == elemento.id { cerrarFicha() } else { abrir(elemento) }
    }

    /// Escape y «Cerrar»: cierran la ficha y devuelven el foco a su fila. El id cerrado
    /// lo da el modelo como respaldo fiable, aunque el foco no haya pasado por una
    /// flecha (Tab + Intro + «Cerrar»); con `filaActiva` a `nil` el foco se perdía.
    private func cerrarFicha() {
        guard let fila = modelo.cerrarFicha() else { return }
        filaActiva = fila.uuidString
        Task { @MainActor in
            await Task.yield()
            focoFila = filaActiva
        }
    }

    private func moverFoco(_ direccion: DireccionNavegacionFilas) -> Bool {
        let ids = modelo.filtrados.map { $0.id.uuidString }
        let indices = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        return NavegacionFilasBrida.mover(direccion, desde: focoFila ?? filaActiva, ids: ids,
                                          indicesPorID: indices, columnas: 1, foco: $focoFila,
                                          activa: &filaActiva, desplazador: desplazadorFoco)
    }

    /// Confirmación en línea bajo la fila: Brida no usa superposiciones nativas (DESIGN.md).
    private func confirmacionQuitar(_ elemento: ElementoX) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(ModeloX.frase("confirmar-quitar", autor: elemento.raiz.usuario) {
                TextosZona02d.t("x.guardados.confirmar-quitar", $0)
            })
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("comun.quitar")) {
                    pendienteQuitar = nil
                    Task { await modelo.quitar(elemento) }
                }
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                Button(TextosZona02d.t("comun.cancelar")) { pendienteQuitar = nil }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .padding(.vertical, Estilo.espacioMicro)
        .padding(.horizontal, Estilo.espacioControl)
    }

    // MARK: - Capturas

    /// Solo capturas (`--ficha-x`, `--quitar-x`): abren la ficha o la confirmación de
    /// «Quitar» del elemento pedido sin simular clics. La app normal nunca lee esto.
    private func aplicarEscenariosCaptura() {
        guard ArgumentosCaptura.esCaptura else { return }
        if let pedido = ArgumentosCaptura.fichaMarcadorX(), let id = UUID(uuidString: pedido),
           modelo.elementos.contains(where: { $0.id == id }) {
            modelo.seleccionar(id)
        }
        if let pedido = ArgumentosCaptura.confirmarQuitarX(), let id = UUID(uuidString: pedido),
           let elemento = modelo.elementos.first(where: { $0.id == id }) {
            pendienteQuitar = elemento
        }
    }

    /// `--enfocar-fila` (solo capturas): deja el aro visible sin simular pulsaciones.
    private func enfocarFilaDeCapturaSiProcede() {
        guard ArgumentosCaptura.esCaptura, let pedido = ArgumentosCaptura.filaEnfocada() else { return }
        let ids = modelo.filtrados.map { $0.id.uuidString }
        guard let id = ids.contains(pedido) ? pedido : ids.first else { return }
        filaActiva = id
        FocoCapturaBrida.reaplicar {
            focoFila = id
            filaActiva = id
        }
    }

    /// `--foco-cierre-x` (solo capturas): abre la ficha del guardado pedido y la cierra por los caminos reales
    /// que usan Intro y «Cerrar»/Escape. El aro queda sobre la fila: es la evidencia de que cerrar la ficha
    /// devuelve el foco. La app normal nunca lee esto.
    private func aplicarFocoCierreDeCaptura() {
        guard ArgumentosCaptura.esCaptura, let pedido = ArgumentosCaptura.focoCierreX() else { return }
        let ids = modelo.filtrados.map { $0.id.uuidString }
        guard let id = ids.contains(pedido) ? pedido : ids.first,
              let uuid = UUID(uuidString: id) else { return }
        modelo.seleccionar(uuid)
        filaActiva = id
        cerrarFicha()
    }
}
