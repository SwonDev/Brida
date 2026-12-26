//
//  VistaServicios.swift — vistas de servicios, evidencia y pruebas
//  `modelos-servicios`
//
//  Solo componentes Brida, con estados de carga, vacío, error y cancelación.
//  Ninguna vista lanza una prueba o arranca un servicio al aparecer.
//

import GestorModelosCore
import SwiftUI

/// Panel de `modelos_servicio` en el Inventario. Respeta la forma elegida en el
/// Inventario: en rejilla, cada servicio es una tarjeta del mismo lenguaje que
/// los modelos instalados; en lista, filas densas.
struct PanelServiciosInventario: View {
    @Environment(AlmacenServicios.self) private var almacen
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    var modo: ModoVistaBrida = .lista

    private func cargar(seccion: String) async {
        if let app { await almacen.cargar(con: app, seccion: seccion) }
    }

    private func enMarcha(_ servicio: ModeloServicio) -> Bool { app?.enMarcha?.modelo(servicio.id) != nil }

    /// «activo · 1,2 GiB»; en marcha y sin medir, «activo · Sin dato».
    static func estado(_ servicio: ModeloServicio, enMarcha: Bool) -> String {
        let texto = servicio.estadoTexto(enMarcha: enMarcha)
        guard enMarcha else { return texto }
        return "\(texto) · \(servicio.memoriaGib.map { FormatoNumeros.gib($0) } ?? FormatoNumeros.textoCatalogo("formato.sinDato"))"
    }

    /// Subtipo legible, sin repetir la modalidad (un subtipo «embedding» no repite «Búsqueda por significado»).
    static func subtipo(_ servicio: ModeloServicio) -> String? {
        guard let bruto = servicio.subtipo, !bruto.isEmpty else { return nil }
        let texto = ModalidadServicio(rawValue: servicio.modalidad ?? "")?.etiqueta(bruto) ?? bruto
        let titulo = PresentacionModalidad.titulo(servicio.modalidad)
        return esRedundante(texto, de: titulo) ? nil : texto
    }

    /// El subtipo repite la modalidad si es la misma palabra, en plural o singular
    /// («Embedding» frente a «Embeddings»): entonces no se muestra como insignia aparte.
    static func esRedundante(_ subtipo: String, de titulo: String) -> Bool {
        let a = normalizarPalabra(subtipo)
        let b = normalizarPalabra(titulo)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let (corta, larga) = a.count <= b.count ? (a, b) : (b, a)
        return larga.hasPrefix(corta) && larga.count - corta.count <= 2
    }

    private static func normalizarPalabra(_ texto: String) -> String {
        texto.lowercased().filter { $0.isLetter }
    }

    /// Resumen de la declaración `modelos-servicios`. Estos mismos modelos ya
    /// están en la tabla del Inventario: el panel nace plegado para no duplicar
    /// el catálogo.
    static func resumen(cantidad: Int, activos: Int) -> String {
        let total = FormatoNumeros.plural(cantidad, TextosZona02c.t("b21.servicio-uno"), TextosZona02c.t("b21.servicio-otros"))
        guard activos > 0 else { return TextosZona02c.t("b21.resumen-sin-activos", total) }
        return TextosZona02c.t("b21.resumen-con-activos", total, FormatoNumeros.plural(activos, TextosZona02c.t("b21.activo-uno"), TextosZona02c.t("b21.activo-otros")))
    }

    private var tituloPlegable: String {
        Self.resumen(cantidad: almacen.servicios.count,
                     activos: almacen.servicios.filter(enMarcha).count)
    }

    var body: some View {
        // `--servicios-abiertos=1` (capturas) despliega el panel para verlo en rejilla.
        DesplegableBrida(tituloPlegable, abierto: ArgumentosCaptura.valor("servicios-abiertos") == "1") {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                Text(TextosZona02c.t("b21.ayuda-servicios"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                switch almacen.fase {
                case .inicial, .cargando:
                    EstadoCargando(seccion: TextosZona02c.t("b21.cargando-modelos-servicio"), forma: .lineas)
                case .error:
                    EstadoSinDatos(titulo: TextosZona02c.t("b21.titulo-sin-servicios"), causa: almacen.errorTexto ?? TextosZona02c.t("comun.sin-causa"),
                                   esError: true) { Task { await cargar(seccion: "inventario") } }
                case .vacio:
                    EstadoSinDatos(titulo: TextosZona02c.t("b21.titulo-sin-servicios-declarados"),
                                   causa: TextosZona02c.t("b21.causa-sin-servicios"), esError: false) {
                        Task { await cargar(seccion: "inventario") }
                    }
                case .listo:
                    if modo == .rejilla {
                        RejillaFilasIguales(minimo: 260, espacio: Estilo.espacioTarjeta) {
                            ForEach(almacen.servicios) { servicio in
                                TarjetaServicio(servicio: servicio, enMarcha: enMarcha(servicio))
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(almacen.servicios) { servicio in
                                HStack(alignment: .center, spacing: Estilo.espacioControl) {
                                    IconoModelo(id: servicio.repo ?? servicio.id, tamano: 20, nombre: servicio.nombre)
                                    Text(NombreModelo.visible(servicio.nombre).nombre).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                                    InsigniaModalidad(clave: servicio.modalidad)
                                    if let subtipo = Self.subtipo(servicio) {
                                        ConteoBrida(subtipo)
                                    }
                                    Spacer(minLength: 0)
                                    Text(Self.estado(servicio, enMarcha: enMarcha(servicio))).font(Estilo.procedencia)
                                        .foregroundStyle(enMarcha(servicio) ? Estilo.estadoActivo : Estilo.textoSecundario)
                                    if let dimension = servicio.dimension {
                                        Text(TextosZona02c.t("b21.dimension", FormatoNumeros.entero(dimension))).font(Estilo.procedencia)
                                            .foregroundStyle(Estilo.textoSecundario)
                                    }
                                }
                                .tooltipBrida([PresentacionEvento.motorPresentado(servicio.motor), servicio.servicio.map { NombreModelo.visible($0).nombre }, servicio.fuente.map { NombreModelo.visible($0).nombre }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                ReglaBrida()
                            }
                        }
                    }
                }
            }
        }
        .task { if let app { await LecturaAlEntrar.servicios(almacen, app, seccion: "inventario") } }
    }
}

/// Tarjeta de un servicio declarado en la rejilla: identidad con logo del
/// fabricante, modalidad con icono, estado y dimensión. Misma superficie que las
/// tarjetas de modelos, sin acciones de carga (el servicio no se instala aquí).
struct TarjetaServicio: View {
    let servicio: ModeloServicio
    let enMarcha: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                IconoModelo(id: servicio.repo ?? servicio.id, tamano: 24, nombre: servicio.nombre)
                Text(NombreModelo.visible(servicio.nombre).recortado(maximo: 40))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .lineLimit(2, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ReglaBrida()
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                InsigniaModalidad(clave: servicio.modalidad)
                if let subtipo = PanelServiciosInventario.subtipo(servicio) {
                    ConteoBrida(subtipo)
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(PanelServiciosInventario.estado(servicio, enMarcha: enMarcha)).font(Estilo.procedencia)
                    .foregroundStyle(enMarcha ? Estilo.estadoActivo : Estilo.textoSecundario)
                Spacer(minLength: 0)
                if let dimension = servicio.dimension {
                    Text(TextosZona02c.t("b21.dimension", FormatoNumeros.entero(dimension)))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
        }
        .margenCaja(Estilo.espacioGrupo)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cajaBrida()
        .tooltipBrida([PresentacionEvento.motorPresentado(servicio.motor), servicio.servicio.map { NombreModelo.visible($0).nombre }, servicio.fuente.map { NombreModelo.visible($0).nombre }]
            .compactMap { $0 }.joined(separator: " · "))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [TextosZona02c.t("b21.etiqueta-servicio", NombreModelo.visible(servicio.nombre).nombre),
             InsigniaModalidad(clave: servicio.modalidad).textoAccesible,
             PanelServiciosInventario.estado(servicio, enMarcha: enMarcha)].joined(separator: ", "))
    }
}

/// Motores de servicio y experimentales en la sección Motores.
struct PanelMotoresServicio: View {
    @Environment(AlmacenServicios.self) private var almacen
    @State private var datosParcialesRegistrados = false
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    private func cargar(seccion: String) async {
        if let app { await almacen.cargar(con: app, seccion: seccion) }
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("b21.titulo-servicios")) {
            switch almacen.fase {
            case .inicial, .cargando:
                EstadoCargando(seccion: TextosZona02c.t("b21.cargando-servicios-motores"), forma: .lineas)
            case .error:
                EstadoSinDatos(titulo: TextosZona02c.t("b21.titulo-sin-motores-servicio"), causa: almacen.errorTexto ?? TextosZona02c.t("comun.sin-causa"),
                               esError: true) { Task { await cargar(seccion: "motores") } }
            case .vacio:
                EstadoSinDatos(titulo: TextosZona02c.t("b21.titulo-sin-motores-declarados"),
                               causa: TextosZona02c.t("b21.causa-sin-motores"),
                               esError: false) { Task { await cargar(seccion: "motores") } }
            case .listo:
                if almacen.completandoLecturas, almacen.estrenando {
                    EstadoCargando(seccion: TextosZona02c.t("b21.cargando-resto-servicios"), forma: .lineas)
                        .onAppear { registrarDatosParcialesSiHaceFalta() }
                }
                // Los servicios son secundarios: el primer pliegue muestra el recuento disponible
                // mientras llega el resto; los detalles siguen plegados por defecto.
                DesplegableBrida(TextosZona02c.t("b21.desplegable-servicios", FormatoNumeros.entero(almacen.motoresRelevantes.count)),
                                 tituloAbierto: TextosZona02c.t("b21.ocultar-servicios")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(almacen.motoresRelevantes, id: \.id) { motor in
                            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                                IconoMotor(id: motor.id, tamano: 18)
                                // Mismo nombre y tipografía que la fila de Inventario; el id va en el tooltip.
                                Text(PresentacionEvento.motorPresentado(motor.id) ?? motor.id)
                                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                                    .lineLimit(1).truncationMode(.tail)
                                // Clasificación neutra: el ámbar se reserva a avisos.
                                ConteoBrida(motor.gestionB21)
                                Spacer(minLength: 0)
                                // Solo la primera cláusula; el estado completo queda en el tooltip.
                                Text(Self.estadoCorto(motor.estadoServicioB21))
                                    .font(Estilo.procedencia)
                                    .foregroundStyle(Estilo.textoSecundario)
                                    .lineLimit(1)
                                    .tooltipBrida(PalabrasServicio.texto(motor.estadoServicioB21))
                                if let codigo = motor.codigoReparacionServicio {
                                    Button(TextosZona02c.t("b21.arreglar-asistente")) {
                                        app?.abrirReparacion(
                                            codigo: codigo,
                                            instancia: IdentificadorInstanciaAsistente.servicio(
                                                codigo: codigo, modelo: motor.id))
                                    }
                                    .buttonStyle(.bridaSecundario)
                                    .fixedSize()
                                    .accessibilityLabel(TextosZona02c.t("b21.arreglar-asistente-accesible", PresentacionEvento.motorPresentado(motor.id) ?? motor.id))
                                }
                            }
                            .tooltipBrida([PalabrasServicio.texto(motor.estadoServicioB21), motor.canalMotivo.map { FrasesServicio.compartidas.t($0) },
                                           motor.versionInstalada].compactMap { $0 }
                                .joined(separator: " · "))
                            ReglaBrida()
                        }
                    }
                }
                .onAppear { registrarDatosParcialesSiHaceFalta() }
                .onChange(of: almacen.motoresRelevantes.count + almacen.servicios.count) { _, _ in
                    registrarDatosParcialesSiHaceFalta()
                }
            }
        }
        .task { if let app { await LecturaAlEntrar.servicios(almacen, app, seccion: "motores") } }
    }

    private func registrarDatosParcialesSiHaceFalta() {
        guard !datosParcialesRegistrados,
              !almacen.motoresRelevantes.isEmpty || !almacen.servicios.isEmpty else { return }
        datosParcialesRegistrados = true
        MedicionArranque.registrar(
            "datos-parciales-pintado", seccion: "motores", origen: "backend-paralelo")
    }

    /// Primera cláusula del estado, con las palabras del idioma de la app; el texto completo queda en el tooltip.
    static func estadoCorto(_ texto: String) -> String {
        let sinDetalle = texto.split(separator: ";").first.map(String.init) ?? texto
        let sinParentesis = sinDetalle.split(separator: "(").first.map(String.init) ?? sinDetalle
        let limpio = sinParentesis.trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.isEmpty ? TextosZona02c.t("comun.sin-dato") : PalabrasServicio.texto(limpio)
    }
}

/// Filtro local por modalidad y subtipo sobre la página ya leída.
struct FiltroModalidad: View {
    @Binding var modalidad: String?
    @Binding var subtipo: String?
    /// En el panel «Filtros» los dos menús van uno bajo otro: 280 pt no dan para dos.
    var vertical = false

    private var opcionesModalidad: [(String?, String)] {
        [(nil as String?, TextosZona02c.t("b21.filtro-todas"))] + ModalidadServicio.allCases.map { (Optional($0.rawValue), $0.titulo) }
    }

    private var opcionesSubtipo: [(String?, String)] {
        guard let clave = modalidad, let modo = ModalidadServicio(rawValue: clave) else { return [(nil, TextosZona02c.t("b21.filtro-cualquiera"))] }
        return [(nil as String?, TextosZona02c.t("b21.filtro-cualquiera"))] + modo.subtipos.map {
            (Optional($0), modo.etiqueta($0))
        }
    }

    var body: some View {
        Group {
            if vertical {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    menus
                }
            } else {
                HStack(spacing: Estilo.espacioControl) { menus }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("b21.filtro-modalidad-accesible"))
    }

    @ViewBuilder
    private var menus: some View {
        MenuBrida(TextosZona02c.t("b21.menu-modalidad"), opciones: opcionesModalidad, seleccion: $modalidad)
        MenuBrida(TextosZona02c.t("b21.menu-subtipo"), opciones: opcionesSubtipo, seleccion: $subtipo)
    }
}

/// Evidencia publicada por HF en la ficha, con lo no verificado visible.
struct EvidenciaVista: View {
    let item: ItemCatalogo

    var body: some View {
        if let evidencia = item.evidenciaB21 {
            VStack(alignment: .leading, spacing: 2) {
                EtiquetaBrida(TextosZona02c.t("b21.evidencia-etiqueta"))
                if let subtipo = item.subtipoB21, let modo = item.modalidad.flatMap(ModalidadServicio.init(rawValue:)) {
                    Text(TextosZona02c.t("b21.evidencia-combinada", modo.titulo, modo.etiqueta(subtipo)))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                }
                ForEach(evidencia.lineas, id: \.self) { linea in
                    Text(linea).font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Resultado de `modelo-probar`: cifras del backend y estados completos.
struct VistaPrueba: View {
    let tipo: String
    let motorId: String
    let pruebaId: String
    let modelo: String?

    @State private var almacen = AlmacenPrueba()

    private var modo: ModalidadServicio? { ModalidadServicio(rawValue: tipo) }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("b21.prueba-local-titulo"), detalle: TextosZona02c.t("b21.prueba-local-detalle")) {
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02c.t("b21.probar")) {
                    Task { await almacen.probar(tipo: tipo, accion: "probar", motorId: motorId,
                                                pruebaId: pruebaId, modelo: modelo) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.fase == .lanzando || almacen.fase == .enCurso)
                Button(TextosZona02c.t("b21.benchmark")) {
                    Task { await almacen.probar(tipo: tipo, accion: "benchmark", motorId: motorId,
                                                pruebaId: pruebaId, modelo: modelo) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.fase == .lanzando || almacen.fase == .enCurso)
                if almacen.cancelable, almacen.fase == .enCurso {
                    Button(TextosZona02c.t("comun.cancelar")) { Task { await almacen.cancelar() } }
                        .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                        .disabled(almacen.jobId.map(almacen.acciones.enVuelo) ?? false)
                }
            }
            if almacen.fase == .enCurso, let error = almacen.errorTexto {
                Text(error).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch almacen.fase {
            case .inicial:
                Text(TextosZona02c.t("b21.sin-prueba")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            case .lanzando, .enCurso:
                EstadoCargando(seccion: TextosZona02c.t("b21.cargando-resultado-prueba"), forma: .lineas)
                if let progreso = almacen.progreso, let total = progreso.total, total > 0 {
                    Text(TextosZona02c.t("b21.progreso-unidades", FormatoNumeros.entero(progreso.hechos ?? 0), FormatoNumeros.entero(total), progreso.unidad ?? ""))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            case .error:
                EstadoSinDatos(titulo: TextosZona02c.t("b21.prueba-fallo-titulo"), causa: almacen.errorTexto ?? TextosZona02c.t("comun.sin-causa"),
                               esError: true) {
                    Task { await almacen.probar(tipo: tipo, accion: "probar", motorId: motorId,
                                                pruebaId: pruebaId, modelo: modelo) }
                }
            case .cancelado:
                Text(TextosZona02c.t("b21.prueba-cancelada")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            case .vacio:
                EstadoSinDatos(titulo: TextosZona02c.t("b21.sin-resultado"),
                               causa: TextosZona02c.t("b21.sin-cifras"), esError: false)
            case .listo:
                if let resultado = almacen.resultado { cifras(resultado) }
            }
        }
        .onDisappear { almacen.detenerObservador() }
        .onAppear { almacen.reeniciarObservadorSiActivo() }
        .task {
#if !BRIDA_SIN_CAPTURAS
            SemillaCapturaServicios.aplicar(ArgumentosCaptura.prueba(), en: almacen)
#endif
        }
    }

    @ViewBuilder
    private func cifras(_ resultado: ResultadoPruebaModelo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let dimension = resultado.dimension {
                FilaClaveValor(TextosZona02c.t("b21.cifra-dimension"), FormatoNumeros.entero(dimension), anchoClave: 150)
            }
            if let positiva = resultado.similitudPositiva {
                FilaClaveValor(TextosZona02c.t("b21.cifra-similitud-positiva"), FormatoNumeros.decimal(positiva), anchoClave: 150)
            }
            if let negativa = resultado.similitudNegativa {
                FilaClaveValor(TextosZona02c.t("b21.cifra-similitud-negativa"), FormatoNumeros.decimal(negativa), anchoClave: 150)
            }
            if let margen = resultado.margen {
                FilaClaveValor(TextosZona02c.t("b21.cifra-margen"), FormatoNumeros.decimal(margen), anchoClave: 150)
            }
            if let acierto = resultado.acierto {
                FilaClaveValor(TextosZona02c.t("b21.cifra-acierto"), FormatoNumeros.decimal(acierto), anchoClave: 150)
            }
            if let idiomas = resultado.aciertoPorIdioma, !idiomas.isEmpty {
                FilaClaveValor(TextosZona02c.t("b21.cifra-por-idioma"), idiomas.keys.sorted().map {
                    TextosZona02c.t("b21.cifra-idioma-linea", $0, FormatoNumeros.decimal(idiomas[$0] ?? 0))
                }.joined(separator: " · "), anchoClave: 150)
            }
            if let cobertura = resultado.cobertura {
                FilaClaveValor(TextosZona02c.t("b21.cifra-cobertura"), FormatoNumeros.decimal(cobertura), anchoClave: 150)
            }
            if let abstencion = resultado.abstencion {
                FilaClaveValor(TextosZona02c.t("b21.cifra-abstencion"), FormatoNumeros.decimal(abstencion), anchoClave: 150)
            }
            if let p50 = resultado.latenciaP50Ms {
                FilaClaveValor(TextosZona02c.t("b21.cifra-latencia-p50"), TextosZona02c.t("b21.cifra-ms", FormatoNumeros.decimal(p50)), anchoClave: 150)
            }
            if let p95 = resultado.latenciaP95Ms {
                FilaClaveValor(TextosZona02c.t("b21.cifra-latencia-p95"), TextosZona02c.t("b21.cifra-ms", FormatoNumeros.decimal(p95)), anchoClave: 150)
            }
            if let textos = resultado.textosS {
                FilaClaveValor(TextosZona02c.t("b21.cifra-textos-s"), FormatoNumeros.decimal(textos), anchoClave: 150)
            }
            if let tokens = resultado.tokensS {
                FilaClaveValor(TextosZona02c.t("b21.cifra-tokens-s"), FormatoNumeros.decimal(tokens), anchoClave: 150)
            }
            FilaClaveValor("ECE", TextosZona02c.t("b21.no-disponible"), anchoClave: 150)
            FilaClaveValor("Brier", TextosZona02c.t("b21.no-disponible"), anchoClave: 150)
            if let motivo = resultado.motivoSinCalibracion {
                Text(motivo).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
