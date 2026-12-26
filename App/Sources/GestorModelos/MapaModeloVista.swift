//
//  MapaModeloVista.swift — el modelo en el centro y, en ramas, todo lo que se sabe de él
//
//  A un lado, para qué se usa; al otro, con qué funciona y qué puede mejorar. Según el ancho son tres columnas,
//  dos o una con el tronco a la izquierda, siempre con los mismos controles. Con columnas, VoiceOver lee primero el
//  modelo, después con qué funciona y al final para qué se usa, estén donde estén; con una, las ramas van en el
//  orden de `Grupo`. Cada nodo es una fila con su acción, que se recorre como cualquier lista; las líneas solo se ven.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Lo que la ficha del modelo puede hacer sin salir de ella. Sin ella, cada acción lleva a donde se hace.
@MainActor
struct AccionesMapa {
    var principal: (titulo: String, etiqueta: String, ejecutar: () -> Void)?
    /// Junto a la principal: trabajar con él en una carpeta.
    var trabajar: (() -> Void)?
    var usarMotor: ((String) -> Void)?
    var instalarMotor: ((String) -> Void)?
    var actualizar: (() -> Void)?
    /// Mirar ahora si le falta algo o hay versión nueva.
    var comprobar: (() -> Void)?
    var medir: (() -> Void)?
    /// Activa o quita una mejora por su clase.
    var cambiarMejora: ((String, Bool) -> Void)?
    /// Cuánto contexto cabe con lo aprendido, y volver a medirlo.
    var memoria: (() -> Void)?
    /// Hay una acción en marcha: ninguna otra puede empezar.
    var ocupado = false
    var avisos: [AvisoMapa] = []
}

/// Cómo se reparte y se resume el mapa. Sin vista, para poder probarlo.
enum PresentacionMapaModelo {
    typealias Grupo = PresentacionHechosModelo.Grupo
    typealias Rama = (grupo: Grupo, filas: [RelacionGrafoConsulta])

    enum Disposicion: Equatable { case tronco, dosColumnas, centro }

    /// Filas de cada rama antes de «Ver más»: con cientos de nodos el mapa sigue cabiendo de un vistazo.
    static let visibles = 3
    /// El servicio no lee más generaciones de un modelo: a partir de ahí el recuento es «o más».
    static let maximoGeneraciones = 200

    /// Con ramas en un solo lado (la ficha de un motor o de un programa) no se deja la otra mitad vacía.
    static func disposicion(ancho: CGFloat, ramas: [Rama]) -> Disposicion {
        let columnas = columnas(ramas)
        if columnas.uso.isEmpty || columnas.base.isEmpty { return .tronco }
        let ancho = ancho / Estilo.escalaLetra
        return ancho >= 920 ? .centro : ancho >= 620 ? .dosColumnas : .tronco
    }

    /// Para qué se usa, a la izquierda; con qué funciona, a la derecha.
    static func columnas(_ ramas: [Rama]) -> (uso: [Rama], base: [Rama]) {
        (ramas.filter { $0.grupo.esDeUso }, ramas.filter { !$0.grupo.esDeUso })
    }

    static func recuento(_ rama: Rama, locale: Locale = IdiomaApp.localeActiva) -> String? {
        let hay = rama.filas.filter { PresentacionHechosModelo.claveAusente($0) == nil }.count
        guard hay > 0 else { return nil }
        let numero = FormatoNumeros.entero(hay, locale: locale)
        return rama.grupo == .generaciones && hay >= maximoGeneraciones ? "\(numero)+" : numero
    }

    static func sinResolver(_ relacion: RelacionGrafoConsulta) -> Bool {
        relacion.tipo == "incidencia" && relacion.nodo.datos?.resuelta == false
    }

    enum Estado: Equatable { case enOrden, pendiente, sinComprobar }

    /// La frase que responde «¿tengo que hacer algo con este modelo?». «Todo en orden» pide una comprobación reciente
    /// que saliera bien y su motor instalado; sin eso, dice qué no se ha podido comprobar. `nil`: Brida no comprueba
    /// esta entidad (no trae el motivo por el que no se sabe).
    static func resumen(_ relaciones: [RelacionGrafoConsulta],
                        locale: Locale = IdiomaApp.localeActiva) -> (texto: String, estado: Estado)? {
        let mejoras = relaciones.filter { $0.tipo == "mejora" && $0.sentido == "saliente" }
        let puestas = mejoras.filter { $0.nodo.datos?.aplicada == true }.count
        let disponibles = mejoras.filter { $0.estado == "verificado" && $0.nodo.datos?.enEspera != true }.count - puestas
        let fallos = relaciones.filter(sinResolver).count
        func cuenta(_ n: Int, _ clave: String) -> String? {
            n == 0 ? nil : FormatoNumeros.plural(n, TextosZona02a.t("ficha.mapa.\(clave).uno", locale: locale),
                                                TextosZona02a.t("ficha.mapa.\(clave).varios", locale: locale), locale: locale)
        }
        let motor = relaciones.contains(where: PresentacionHechosModelo.motorSinListo)
            ? TextosZona02a.t("ficha.mapa.motor-no-listo", locale: locale) : nil
        let archivos = mejoras.contains(where: PresentacionHechosModelo.faltanArchivos)
            ? TextosZona02a.t("ficha.mapa.sin-comprobar.ausente", locale: locale) : nil
        let partes = [archivos, motor, cuenta(fallos, "fallo"), cuenta(disponibles, "mejora")].compactMap { $0 }
        if !partes.isEmpty { return (partes.joined(separator: " · "), .pendiente) }
        if mejoras.contains(where: { PresentacionHechosModelo.sinComprobar($0) && $0.nodo.datos?.motivo != nil }) {
            return (TextosZona02a.t("ficha.mapa.no-comprobado", locale: locale), .sinComprobar)
        }
        guard mejoras.contains(where: { $0.estado == "ninguno" }) else { return nil }
        let elegidos = relaciones.filter(PresentacionHechosModelo.esMotorElegido)
        guard !elegidos.isEmpty, elegidos.allSatisfy({ $0.datos?.instalado == true }) else {
            return (TextosZona02a.t("ficha.mapa.motor-sin-comprobar", locale: locale), .sinComprobar)
        }
        return (TextosZona02a.t("ficha.mapa.nada-pendiente", locale: locale), .enOrden)
    }
}

struct MapaModeloVista: View {
    let relaciones: [RelacionGrafoConsulta]
    let origen: IdFichaUniversal
    let titulo: String
    var acciones = AccionesMapa()

    @State private var ancho: CGFloat = 0
    @State private var desplegadas: Set<PresentacionHechosModelo.Grupo> = []
    /// Lo último que se pulsó: si varias filas hacen lo mismo, ahí se enseña cómo va.
    @State private var pulsada: String?
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(GestorVentanasFicha.self) private var gestorFichas: GestorVentanasFicha?
    @Environment(\.openWindow) private var openWindow

    /// Altura del rótulo de cada rama: las líneas salen de su mitad.
    private static let altoRotulo: CGFloat = 20
    /// Donde empieza la línea de 1 pt centrada en el rótulo.
    private static let mitadRotulo = (altoRotulo - 1) / 2
    private static let anchoTronco: CGFloat = 20
    private static let anchoCentro: CGFloat = 232

    private var ramas: [PresentacionMapaModelo.Rama] { PresentacionHechosModelo.grupos(relaciones) }

    var body: some View {
        let columnas = PresentacionMapaModelo.columnas(ramas)
        Group {
            switch PresentacionMapaModelo.disposicion(ancho: ancho, ramas: ramas) {
            case .centro:
                HStack(alignment: .top, spacing: 0) {
                    columna(columnas.uso, tronco: .trailing).accessibilitySortPriority(1)
                    union
                    centro(apaisado: false).frame(width: Self.anchoCentro).accessibilitySortPriority(3)
                    union
                    columna(columnas.base, tronco: .leading).accessibilitySortPriority(2)
                }
            case .dosColumnas:
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    if tieneCentro { centro(apaisado: true) }
                    HStack(alignment: .top, spacing: Estilo.espacioSeccion) {
                        columna(columnas.base, tronco: .leading)
                        columna(columnas.uso, tronco: .leading)
                    }
                }
            case .tronco:
                VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    if tieneCentro { centro(apaisado: false) }
                    columna(ramas, tronco: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("ficha.mapa.etiqueta", titulo))
    }

    // MARK: El modelo

    /// Un motor o un programa ya llevan su nombre en la ficha: repetirlo solo sirve si hay algo más que decir.
    private var tieneCentro: Bool {
        acciones.principal != nil || !avisosDelCentro.isEmpty || PresentacionMapaModelo.resumen(relaciones) != nil
    }

    private func centro(apaisado: Bool) -> some View {
        let disposicion = apaisado ? AnyLayout(HStackLayout(spacing: Estilo.espacioTarjeta))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Estilo.espacioGrupo))
        return disposicion {
            identidad.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Estilo.espacioControl) {
                if let trabajar = acciones.trabajar {
                    Button(TextosZona02c.t("trabajar.con-el"), action: trabajar).buttonStyle(.bridaSecundario).disabled(acciones.ocupado)
                }
                if let principal = acciones.principal {
                    Button(principal.titulo, action: principal.ejecutar)
                        .buttonStyle(.bridaPrimario)
                        .disabled(acciones.ocupado)
                        .accessibilityLabel(principal.etiqueta)
                }
            }
        }
        .padding(Estilo.espacioGrupo)
        .cajaBrida(borde: Estilo.lineaFuerte)
        .focusSection()
        .accessibilityElement(children: .contain)
    }

    /// Nombre, si hay algo pendiente y cómo va lo último que se pidió.
    private var identidad: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(titulo).font(Estilo.mono(15)).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let resumen = PresentacionMapaModelo.resumen(relaciones) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Group {
                        switch resumen.estado {
                        case .enOrden: IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                        case .pendiente: IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                        case .sinComprobar: IconoPixel(.informacion).foregroundStyle(Estilo.iconoTerciario)
                        }
                    }
                    .accessibilityHidden(true)
                    Text(resumen.texto).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(avisosDelCentro) { AvisoMapaVista(aviso: $0) }
        }
    }

    /// Lo que se ve ahora en cada rama, sin lo que queda tras «Ver más».
    private var filasALaVista: [RelacionGrafoConsulta] { ramas.flatMap(aLaVista) }

    private func aLaVista(_ rama: PresentacionMapaModelo.Rama) -> [RelacionGrafoConsulta] {
        desplegadas.contains(rama.grupo) ? rama.filas : Array(rama.filas.prefix(PresentacionMapaModelo.visibles))
    }

    private var avisosDelCentro: [AvisoMapa] {
        let filas = filasALaVista
        return acciones.avisos.filter { $0.fila(en: filas, pulsada: pulsada) == nil }
    }

    private var union: some View {
        Rectangle().fill(Estilo.lineaFuerte)
            .frame(width: Self.anchoTronco, height: 1)
            .padding(.top, Self.mitadRotulo)
            .accessibilityHidden(true)
    }

    // MARK: Ramas

    private func columna(_ ramas: [PresentacionMapaModelo.Rama], tronco: HorizontalEdge) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(ramas.enumerated()), id: \.element.grupo) { posicion, rama in
                vistaRama(rama, tronco: tronco)
                    .padding(.bottom, posicion == ramas.count - 1 ? 0 : Estilo.espacioTarjeta)
                    .overlay(alignment: tronco == .leading ? .topLeading : .topTrailing) {
                        lineaTronco(primera: posicion == 0, ultima: posicion == ramas.count - 1)
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .focusSection()
        .accessibilityElement(children: .contain)
    }

    /// El tramo de tronco de una rama: de rótulo a rótulo, sin sobrar por arriba ni por abajo.
    private func lineaTronco(primera: Bool, ultima: Bool) -> some View {
        Rectangle().fill(Estilo.lineaFuerte)
            .frame(width: 1)
            .frame(maxHeight: ultima ? (primera ? 0 : Self.mitadRotulo + 1) : .infinity, alignment: .top)
            .padding(.top, primera && !ultima ? Self.mitadRotulo : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func vistaRama(_ rama: PresentacionMapaModelo.Rama, tronco: HorizontalEdge) -> some View {
        let nombre = TextosZona02a.t(rama.grupo.clave), recuento = PresentacionMapaModelo.recuento(rama)
        let abierta = desplegadas.contains(rama.grupo), sobran = rama.filas.count - PresentacionMapaModelo.visibles
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                if tronco == .leading { ramal.frame(width: Self.anchoTronco - Estilo.espacioControl) }
                IconoPixel(rama.grupo.icono).foregroundStyle(Estilo.iconoTerciario)
                EtiquetaBrida(nombre)
                if let recuento {
                    Text(recuento).font(Estilo.etiqueta).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
                }
                if tronco == .trailing { ramal } else { Spacer(minLength: 0) }
            }
            .frame(height: Self.altoRotulo)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([nombre, recuento].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                ForEach(aLaVista(rama)) { relacion in
                    let suyos = acciones.avisos.filter { $0.fila(en: filasALaVista, pulsada: pulsada) == relacion.id }
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        fila(relacion)
                        ForEach(suyos) { AvisoMapaVista(aviso: $0) }
                    }
                }
                if sobran > 0 {
                    Button(abierta ? TextosZona02a.t("ficha.mapa.ver-menos")
                           : TextosZona02a.t("ficha.mapa.ver-mas", FormatoNumeros.entero(sobran))) {
                        if abierta { desplegadas.remove(rama.grupo) } else { desplegadas.insert(rama.grupo) }
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(abierta ? TextosZona02a.t("ficha.mapa.ver-menos-de", nombre)
                                        : TextosZona02a.t("ficha.mapa.ver-mas-de", FormatoNumeros.entero(sobran), nombre))
                }
            }
            .padding(tronco == .leading ? .leading : .trailing, Self.anchoTronco)
        }
        .accessibilityElement(children: .contain)
    }

    private var ramal: some View {
        Rectangle().fill(Estilo.lineaFuerte).frame(height: 1).frame(maxWidth: .infinity)
    }

    // MARK: Nodos

    private func fila(_ relacion: RelacionGrafoConsulta) -> some View {
        let titulo = PresentacionHechosModelo.titulo(relacion)
        let detalle = PresentacionHechosModelo.detalle(relacion)
        let ausente = PresentacionHechosModelo.claveAusente(relacion) != nil
        return HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 2) {
                if let ficha = PresentacionHechosModelo.ficha(relacion, titulo: titulo) {
                    Button { abrir(ficha) } label: { nombre(titulo, relacion) }
                        .buttonStyle(EstiloBotonPlanoBrida(margen: -3))
                        .accessibilityLabel(TextosZona02a.t("entidad.abrir-ficha", titulo))
                } else {
                    nombre(titulo, relacion)
                }
                if !detalle.isEmpty {
                    Text(detalle).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                        .lineLimit(relacion.tipo == "hallazgo" ? 3 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let accion = PresentacionHechosModelo.accion(relacion) {
                Button(TextosZona02a.t(accion.clave)) { ejecutar(accion, relacion, titulo: titulo) }
                    .buttonStyle(.bridaSecundario)
                    .fixedSize()
                    .disabled(acciones.ocupado && accion.cambiaElModelo
                              || accion == .comprobar && acciones.avisos.contains { $0.asunto == .comprobar && $0.enMarcha })
                    .accessibilityLabel(ausente ? TextosZona02a.t(accion.clave) : "\(TextosZona02a.t(accion.clave)): \(titulo)")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func nombre(_ titulo: String, _ relacion: RelacionGrafoConsulta) -> some View {
        let ausente = PresentacionHechosModelo.claveAusente(relacion) != nil
        return HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            if let tinte = PresentacionHechosModelo.marca(relacion).map(color) {
                Circle().fill(tinte).frame(width: 6, height: 6)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                    .accessibilityHidden(true)
            }
            Text(titulo).font(ausente ? Estilo.descripcion : Estilo.cuerpo)
                .foregroundStyle(ausente ? Estilo.textoSecundario : Estilo.texto)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func color(_ marca: PresentacionHechosModelo.Marca) -> Color {
        switch marca {
        case .activo: Estilo.estadoActivo
        case .pendiente: Estilo.estadoTrabajando
        case .fallo: Estilo.estadoError
        }
    }

    // MARK: Acciones

    private func ejecutar(_ accion: PresentacionHechosModelo.Accion, _ relacion: RelacionGrafoConsulta, titulo: String) {
        pulsada = relacion.id
        switch accion {
        case let .usarMotor(motor): enLaFicha(acciones.usarMotor.map { usar in { usar(motor) } })
        case let .instalarMotor(motor, _): enLaFicha(acciones.instalarMotor.map { instalar in { instalar(motor) } })
        case .actualizar: enLaFicha(acciones.actualizar)
        case .comprobar: enLaFicha(acciones.comprobar)
        case .memoria: enLaFicha(acciones.memoria)
        case .enSuFicha: enLaFicha(nil)
        case let .activarMejora(clase), let .descargarMejora(clase): enLaFicha(acciones.cambiarMejora.map { hacer in { hacer(clase, true) } })
        case let .quitarMejora(clase), let .cancelarMejora(clase): enLaFicha(acciones.cambiarMejora.map { hacer in { hacer(clase, false) } })
        case .medir:
            if let medir = acciones.medir { medir() } else { ir(a: "motores", pestana: ModoVistaMotores.benchmarks.rawValue) }
        case let .fichaMotor(motor):
            abrir(IdFichaUniversal(tipo: .motor, referencia: motor, titulo: nil))
        case let .fichaHF(repo):
            let id = IdFichaModelo(origen: .hf, id: IdFichaModelo.clave(repo), referencia: repo, titulo: repo)
            gestorFichas?.abrir(id)
            openWindow(id: VentanaFichaScene.id, value: id)
        case let .mostrarArchivo(ruta):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ruta)])
        case let .publicacion(url): NSWorkspace.shared.open(url)
        case .abrirFicha:
            if let ficha = PresentacionHechosModelo.ficha(relacion, titulo: titulo) { abrir(ficha) }
        case .programa, .conectar: ir(a: "harnesses", pestana: PestanaVistaHarnesses.conectar.rawValue)
        case .seccionX: ir(a: "x")
        case .explorador: ir(a: "hf")
        case .actividad: ir(a: "actividad")
        case .descargas: ir(a: "descargas")
        case .almacenamiento: ir(a: "almacenamiento")
        case .motores: ir(a: "motores")
        }
    }

    /// Lo que solo se puede hacer en la ficha del modelo se hace ahí; desde otra ficha, se abre la suya.
    private func enLaFicha(_ hacer: (() -> Void)?) {
        if let hacer { return hacer() }
        let modelo = origen.idGrafo?.hasPrefix("modelo:") == true ? origen.idGrafo?.dropFirst(7).description : nil
        if let modelo { abrir(IdFichaUniversal(tipo: .modelo, referencia: modelo, titulo: titulo)) }
    }

    private func abrir(_ destino: IdFichaUniversal) {
        // Un modelo o una generación instalados tienen su ficha completa; los demás, la de sus relaciones.
        let ficha = destino.conFichaPropia(modelos: app?.inventario.valor ?? [])
        guard ficha.valido else { return }
        secciones?.solicitarFicha(ficha, desde: origen)
        openWindow(id: VentanaFichaUniversalScene.id, value: ficha)
    }

    private func ir(a id: String, pestana: String? = nil) {
        guard let seccion = Seccion.todasPorId[id] else { return }
        if pestana != nil { secciones?.solicitarControl(seccion: id, pestana: pestana) }
        secciones?.seleccionar(seccion)
    }
}

extension IdFichaUniversal {
    /// La misma entidad en su ficha completa: un nodo `modelo:` del inventario se abre como modelo.
    func conFichaPropia(modelos: [FilaModelo]) -> IdFichaUniversal {
        guard tipo == .grafo || tipo == .modelo else { return self }
        let id = tipo == .modelo ? referencia : referencia.hasPrefix("modelo:") ? String(referencia.dropFirst(7)) : nil
        guard let id else { return self }
        if let fila = modelos.first(where: { $0.modelo.idBackend == id || $0.repo == id }) {
            return IdFichaUniversal(tipo: .modelo, referencia: fila.id, titulo: fila.modelo.nombreVisible)
        }
        return IdFichaUniversal(tipo: .grafo, referencia: "modelo:\(id)", titulo: titulo)
    }
}
