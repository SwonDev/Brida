//
//  VistaXGuardados.swift — lo guardado de X por temas o por colecciones
//
//  Cada fila dice quién, cuándo, qué cuenta y qué nombra; si hay imagen, va al final. Abre su ficha debajo (clic o Intro);
//  las flechas recorren la lista en el orden en que se ve y Escape cierra la ficha y devuelve el foco a su fila. Con la
//  casilla, ⌘ clic, ⇧ clic, espacio o ⇧ y las flechas se marcan varias. Quitar no pregunta: se recupera desde el aviso o con ⌘Z.
//

import GestorModelosCore
import SwiftUI

/// Medidas de la lista. Las filas y el esqueleto de carga (`EsqueletosBrida`) usan las mismas para no saltar.
enum MedidasListaX {
    static let ancho: CGFloat = 860
    /// Hasta aquí se lee como una línea.
    static let texto: CGFloat = 640
    static let miniatura = CGSize(width: 96, height: 64)
    /// La casilla o el punto de lo que falta por leer.
    static let margen: CGFloat = 16
    /// El corazón y el menú de cada fila.
    static let lateral: CGFloat = 60
    static let altoAcciones: CGFloat = 28
}

struct VistaXGuardados: View {
    let modelo: ModeloX
    let analizador: AnalizadorGuardadosX
    let alTraerMarcadores: () -> Void
    var alPreguntar: () -> Void = {}
    var alEditarCategoria: (UUID) -> Void = { _ in }
    var alOrganizar: () -> Void = {}
    var alEtiquetar: (Set<UUID>) -> Void = { _ in }
    var trayendo = false

    /// Desde dónde se extiende la selección con ⇧.
    @State private var ancla: UUID?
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
                titulo: trayendo ? TextosZona02e.t("x.guardados.trayendo-titulo") : TextosZona02d.t("x.guardados.vacio-titulo"),
                causa: trayendo ? TextosZona02e.t("x.guardados.trayendo-causa") : TextosZona02d.t("x.guardados.vacio-causa"),
                esError: false,
                accion: trayendo ? nil : TextosZona02e.t("x.marcadores.traer"),
                refrescar: trayendo ? nil : alTraerMarcadores
            )
            .centrado()
        case .listo:
            if modelo.filtrados.isEmpty, modelo.buscandoParecidas {
                InsigniaBrida(TextosZona02e.t("x.buscar.buscando"), tono: .trabajando).frame(maxWidth: .infinity, minHeight: 200)
            } else if modelo.filtrados.isEmpty {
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
        let primero = modelo.grupos.first?.id
        return VStack(alignment: .leading, spacing: 0) {
            avisoPendientes
            FilasRecicladas(modelo.grupos.flatMap { [.grupo($0)] + $0.elementos.map(Renglon.publicacion) },
                            id: \.id, altoEstimado: 104) { renglon, _ in
                switch renglon {
                case let .grupo(grupo):
                    cabecera(grupo, primera: grupo.id == primero)
                case let .publicacion(elemento):
                    VStack(alignment: .leading, spacing: 0) {
                        fila(elemento)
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
        .onDeleteCommand { quitar(modelo.seleccion.isEmpty ? focoFila.flatMap(UUID.init(uuidString:)).map { [$0] } ?? [] : modelo.seleccion) }
        .onCommand(#selector(NSResponder.selectAll(_:))) { modelo.seleccion = Set(modelo.filtrados.map(\.id)) }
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

    private func cabecera(_ grupo: ModeloX.Grupo, primera: Bool) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(grupo.titulo).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(FormatoNumeros.entero(grupo.elementos.count))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                if grupo.id == ModeloX.grupoSinCategoria, grupo.elementos.count >= 3 {
                    Spacer(minLength: Estilo.espacioControl)
                    Button(TextosZona02e.t("x.organizar"), action: alOrganizar)
                        .buttonStyle(.bridaSecundario)
                        .tooltipBrida(TextosZona02e.t("x.organizar.ayuda"))
                }
                if let categoria = grupo.categoria {
                    Spacer(minLength: Estilo.espacioControl)
                    MenuAccionesBrida(TextosZona02e.t("x.categoria.acciones", grupo.titulo), acciones: [
                        AccionMenuBrida(titulo: TextosZona02e.t("x.categoria.editar")) { alEditarCategoria(categoria) },
                        AccionMenuBrida(titulo: TextosZona02e.t("x.seleccionar-todas")) { modelo.seleccion.formUnion(grupo.elementos.map(\.id)) },
                    ], estiloIconoFila: true, iconoSiempreVisible: true, alinearMenuDerecha: true, icono: .masAcciones)
                }
            }
            .accessibilityElement(children: .contain)
            .padding(.horizontal, Estilo.espacioControl)
            ReglaBrida()
        }
        .padding(.top, primera ? 0 : Estilo.espacioSeccion)
    }

    /// Cómo va la lectura y, si se ha parado, por qué: dicho una vez para todas.
    @ViewBuilder
    private var avisoPendientes: some View {
        if modelo.pendientes > 0, let texto = Self.situacion(analizador, pendientes: modelo.pendientes, total: modelo.elementos.count) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                Text(texto)
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if analizador.enPausa {
                    Button(TextosZona02e.t("x.lectura.seguir")) { analizador.enPausa = false }.buttonStyle(.bridaSecundario)
                } else if analizador.espera == nil {
                    Button(TextosZona02e.t("x.lectura.pausar")) { analizador.enPausa = true }.buttonStyle(.bridaSecundario)
                } else if analizador.espera != .ocupado {
                    Button(TextosZona02e.t("x.pendientes.elegir-modelo")) {
                        if let inventario = Seccion.todasPorId["inventario"] { secciones.seleccionar(inventario) }
                    }
                    .buttonStyle(.bridaSecundario)
                }
            }
            .bandaBrida(margen: 0)
        }
    }

    private static func situacion(_ analizador: AnalizadorGuardadosX, pendientes: Int, total: Int) -> String? {
        if analizador.enPausa { return TextosZona02e.t("x.lectura.en-pausa", FormatoNumeros.entero(pendientes)) }
        if let espera = analizador.espera { return aviso(espera, pendientes: pendientes) }
        guard analizador.leyendo else { return nil }
        return TextosZona02e.t("x.lectura.van", FormatoNumeros.entero(total - pendientes), FormatoNumeros.entero(total))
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

    private func fila(_ elemento: ElementoX) -> some View {
        FilaGuardadoX(
            elemento: elemento, marcada: modelo.seleccion.contains(elemento.id), marcando: !modelo.seleccion.isEmpty,
            abierta: modelo.seleccionado == elemento.id, analizando: analizador.analizando == elemento.id, foco: $focoFila,
            acciones: { acciones(elemento) }, alPulsar: { pulsar(elemento) }, alAbrir: { abrir(elemento) },
            alMarcar: { marcar(elemento) },
            alDestacar: { destacar([elemento.id], elemento.marcador?.favorita != true) },
            alVolver: volver, alMover: moverFoco, alExtender: { extender(elemento, $0) })
    }

    /// Lo que se puede hacer con una; si está entre las marcadas, con todas ellas.
    private func acciones(_ elemento: ElementoX) -> [AccionMenuBrida] {
        let ids = modelo.elegidas(con: elemento.id)
        var acciones: [AccionMenuBrida] = []
        if ids.count == 1 {
            acciones = [
                AccionMenuBrida(titulo: TextosBrida.texto("x.ficha.abrir-en-x", respaldo: "Abrir en X")) {
                    if let url = URL(string: elemento.raiz.urlCanonica) { modelo.abrirEnlace(url) }
                },
                AccionMenuBrida(titulo: TextosZona02e.t("x.chat.preguntar")) { abrir(elemento); alPreguntar() },
                AccionMenuBrida(titulo: TextosZona02e.t("x.seleccionar")) { modelo.seleccion.insert(elemento.id); ancla = elemento.id },
            ]
        }
        let destacadas = modelo.elementos.filter { ids.contains($0.id) }.allSatisfy { $0.marcador?.favorita == true }
        acciones += [
            AccionMenuBrida(titulo: TextosZona02e.t(destacadas ? "x.favorita.quitar" : "x.favorita.poner")) { destacar(ids, !destacadas) },
            AccionMenuBrida(titulo: TextosZona02e.t("x.etiquetas.menu")) { alEtiquetar(ids) },
            AccionMenuBrida(titulo: TextosZona02e.t("x.enlaces.copiar")) { modelo.copiarEnlaces(de: ids) },
        ]
        for (indice, categoria) in modelo.categorias.enumerated() {
            let dentro = ids.allSatisfy { modelo.categoriasDe[$0]?.contains(categoria.id) == true }
            acciones.append(AccionMenuBrida(titulo: categoria.titulo, marcada: dentro, abreGrupo: indice == 0) {
                Task { await modelo.poner(ids, en: categoria.id, !dentro).map(modelo.avisar) }
            })
        }
        acciones.append(AccionMenuBrida(titulo: TextosZona02d.t("comun.quitar"), destructiva: true, abreGrupo: true) { quitar(ids) })
        return acciones
    }

    private func destacar(_ ids: Set<UUID>, _ favorita: Bool) {
        Task { await modelo.destacar(ids, favorita).map(modelo.avisar) }
    }

    /// La casilla y la barra espaciadora.
    private func marcar(_ elemento: ElementoX) {
        if modelo.seleccion.isEmpty { modelo.cerrarFicha() }
        modelo.seleccion.formSymmetricDifference([elemento.id])
        ancla = elemento.id
    }

    /// ⇧ y una flecha: el tramo crece o mengua hasta la siguiente.
    private func extender(_ elemento: ElementoX, _ paso: Int) {
        let ids = modelo.filtrados.map(\.id)
        guard let aqui = ids.firstIndex(of: elemento.id), ids.indices.contains(aqui + paso) else { return }
        let desde = modelo.seleccion.isEmpty ? elemento.id : ancla ?? elemento.id
        modelo.cerrarFicha()
        ancla = desde
        modelo.seleccion = Self.tramo(ids, desde: desde, hasta: ids[aqui + paso])
        filaActiva = ids[aqui + paso].uuidString
        focoFila = filaActiva
        desplazadorFoco?.desplazar(ids[aqui + paso].uuidString, a: nil)
    }

    private func quitar(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        // El foco pasa a la siguiente que se queda.
        let lista = modelo.filtrados.map(\.id)
        if let ultima = lista.lastIndex(where: ids.contains) {
            let vecina = lista[ultima...].first { !ids.contains($0) } ?? lista[..<ultima].last { !ids.contains($0) }
            filaActiva = vecina?.uuidString
        }
        Task {
            await modelo.quitar(ids)
            focoFila = filaActiva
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

    /// Quién y cuándo lo publicó; si no se sabe cuándo, cuándo se guardó.
    static func procedencia(_ elemento: ElementoX) -> String {
        var partes = [ModeloX.autor(elemento.raiz.usuario)]
        partes.append(elemento.raiz.fecha.map { FormatoNumeros.fecha($0) }
            ?? TextosBrida.texto("x.ficha.guardado-el", respaldo: "Guardado el %@", causa: FormatoNumeros.fecha(elemento.procedencia.capturadaEn)))
        if !elemento.respuestas.isEmpty {
            partes.append(FormatoNumeros.plural(1 + elemento.respuestas.count, TextosZona02e.t("x.mensaje-uno"), TextosZona02e.t("x.mensaje-otros")))
        }
        return partes.joined(separator: " · ")
    }

    static func etiquetaFila(_ elemento: ElementoX) -> String {
        let guardada = FormatoNumeros.fecha(elemento.procedencia.capturadaEn)
        let estado = PresentacionMarcadorX.insignia(elemento).texto
        let quien = URLCanonicaX.esSinUsuario(elemento.raiz.usuario)
            ? TextosZona02e.t("x.sin-autor.etiqueta-fila", guardada, estado)
            : TextosBrida.texto("x.guardados.etiqueta-fila",
                                respaldo: "Publicación de @%@, guardada el %@. Estado: %@. Intro abre la ficha.",
                                argumentos: [elemento.raiz.usuario, guardada, estado])
        let destacada = elemento.marcador?.favorita == true ? [TextosZona02e.t("x.favorita")] : []
        return ([titular(elemento), quien] + destacada).joined(separator: ". ")
    }

    // MARK: - Ficha y foco

    private func ficha(_ elemento: ElementoX) -> some View {
        VistaFichaMarcadorX(elemento: elemento, modelo: modelo, analizador: analizador, alPreguntar: alPreguntar, alEtiquetar: { alEtiquetar([elemento.id]) }, alCerrar: cerrarFicha)
    }

    private func abrir(_ elemento: ElementoX) {
        modelo.seleccionar(elemento.id)
        filaActiva = elemento.id.uuidString
    }

    /// Con ⌘ se marca o se desmarca; con ⇧, todo lo que haya desde la última; sin nada, se abre.
    private func pulsar(_ elemento: ElementoX) {
        let teclas = NSApp?.currentEvent?.modifierFlags.intersection([.command, .shift]) ?? []
        if teclas.contains(.shift), let desde = ancla ?? modelo.seleccionado {
            modelo.seleccion.formUnion(Self.tramo(modelo.filtrados.map(\.id), desde: desde, hasta: elemento.id))
        } else if teclas.contains(.command) || !modelo.seleccion.isEmpty {
            // Con una ficha abierta, la primera marcada es la suya, como en Finder.
            if modelo.seleccion.isEmpty, let abierta = modelo.cerrarFicha(), abierta != elemento.id { modelo.seleccion = [abierta] }
            modelo.seleccion.formSymmetricDifference([elemento.id])
            ancla = elemento.id
        } else {
            ancla = elemento.id
            alternar(elemento)
        }
    }

    static func tramo(_ ids: [UUID], desde: UUID, hasta: UUID) -> Set<UUID> {
        guard let una = ids.firstIndex(of: desde), let otra = ids.firstIndex(of: hasta) else { return [hasta] }
        return Set(ids[min(una, otra)...max(una, otra)])
    }

    /// Escape: primero suelta las marcadas; si no hay, cierra la ficha.
    private func volver() {
        if modelo.seleccion.isEmpty { cerrarFicha() } else { modelo.seleccion = [] }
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

    // MARK: - Capturas

    /// Solo capturas (`--ficha-x`, `--marcar-x`): abren la ficha o marcan el elemento pedido sin simular clics. La app
    /// normal nunca lee esto.
    private func aplicarEscenariosCaptura() {
        guard ArgumentosCaptura.esCaptura else { return }
        if let pedido = ArgumentosCaptura.fichaMarcadorX(), let id = UUID(uuidString: pedido),
           modelo.elementos.contains(where: { $0.id == id }) {
            modelo.seleccionar(id)
        }
        if let pedido = ArgumentosCaptura.marcarX(), let id = UUID(uuidString: pedido),
           modelo.elementos.contains(where: { $0.id == id }) {
            modelo.seleccion = [id]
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
