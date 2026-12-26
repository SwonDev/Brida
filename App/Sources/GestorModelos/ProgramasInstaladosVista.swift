//
//  ProgramasInstaladosVista.swift — los programas que ya están en este Mac, con su conexión a un clic
//
//  Sale de `ConectorHarnesses.conexiones()`, lo mismo que usan la barra y el Asistente: qué está instalado, qué está
//  preparado y con qué modelo, qué usa por su cuenta y por qué no se puede con lo demás. No espera a la detección de versiones.
//

import GestorModelosCore
import SwiftUI

/// En qué punto está un programa instalado y qué se puede hacer con él.
enum SituacionPrograma: Equatable {
    /// `propio`: el modelo de Brida que ya usa por su cuenta.
    case porConectar(propio: String?)
    /// Brida le preparó un perfil aparte: el programa de siempre no cambia. `otroModelo`: el elegido arriba no es el suyo.
    case aparte(modelo: String, propio: String?, otroModelo: Bool, seAbre: Bool)
    /// Brida añadió el modelo a la lista del propio programa, donde se elige.
    case enSuLista(modelo: String, otroModelo: Bool)
    /// El modelo con el que se preparó ya no está.
    case sinSuModelo
    /// El perfil aparte ya no usa un modelo de Brida.
    case perfilCambiado
    /// Brida ya le pasa los modelos, o no se puede: lo explica el texto.
    case sinBoton(String)
    /// OMP, el programa principal: Brida lo instala, le pasa los modelos y lo abre con el elegido. `abriendo`: ya se le ha pedido.
    case principal(PasoPrincipal, modelo: String?, abriendo: Bool)

    init(_ estado: EstadoConexionPersona, modeloElegido: String?) {
        let propio = estado.modeloPropio.map(Self.nombre)
        if estado.perfilCambiado {
            self = .perfilCambiado
            return
        }
        guard estado.conectado, let modelo = estado.modelo else {
            self = estado.conectado ? .sinSuModelo : estado.impedimento.map(SituacionPrograma.sinBoton) ?? .porConectar(propio: propio)
            return
        }
        let otroModelo = modeloElegido != nil && modelo.idBackend != modeloElegido
        if estado.faltaModelo {
            self = .sinSuModelo
        } else if let inicio = estado.inicio {
            self = .aparte(modelo: Self.nombre(modelo), propio: propio, otroModelo: otroModelo,
                           seAbre: inicio.conversa && estado.instalado)
        } else {
            self = .enSuLista(modelo: Self.nombre(modelo), otroModelo: otroModelo)
        }
    }

    private static func nombre(_ modelo: ModeloPerfilHarness) -> String {
        AlmacenAliasModelos.compartido.nombre(
            de: modelo.idBackend, porDefecto: PresentacionEvento.nombreDeModelo(nombre: modelo.nombre, id: modelo.idBackend))
    }

    func texto(_ programa: String) -> String {
        switch self {
        case .porConectar(nil): TextosZona02c.t("harness.sin-conectar")
        case let .porConectar(propio?): TextosZona02c.t("harness.usa-por-su-cuenta", programa, propio)
        case let .aparte(modelo, _, _, _): TextosZona02c.t("harness.listo-aparte", modelo, programa)
        case let .enSuLista(modelo, _): TextosZona02c.t("harness.en-su-lista", modelo, programa)
        case .sinSuModelo: TextosZona02c.t("harness.sin-su-modelo")
        case .perfilCambiado: TextosZona02c.t("harness.perfil-cambiado")
        case let .sinBoton(motivo): motivo
        case let .principal(paso, modelo, abriendo): Self.texto(paso, modelo: modelo, abriendo: abriendo)
        }
    }

    private static func texto(_ paso: PasoPrincipal, modelo: String?, abriendo: Bool) -> String {
        switch paso {
        case let .falta(_, conTern): TextosZona02c.t(conTern ? "terminal.omp-falta" : "terminal.omp-falta-solo")
        case let .instalando(pieza, bajados, total): PasoPrincipal.avance(pieza, bajados, total)
        case let .error(motivo): motivo
        case .listo where abriendo: TextosZona02c.t("terminal.omp-abriendo")
        case let .listo(aviso):
            [modelo.map { TextosZona02c.t("terminal.omp-listo", $0) } ?? TextosZona02c.t("terminal.omp-sin-modelo"), aviso]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    /// Para «Detalles»: qué hace «Desconectar» en este programa y, si tiene un perfil aparte, qué modelo usa el de siempre.
    func detalle(_ estado: EstadoConexionPersona) -> String? {
        guard estado.conectado else { return nil }
        guard estado.inicio != nil || estado.perfilCambiado else {
            return TextosZona02c.t("harness.detalle.desconectar-lista", estado.nombre)
        }
        let elDeSiempre = if case let .aparte(_, propio?, _, _) = self {
            TextosZona02c.t("harness.detalle.el-de-siempre-usa", estado.nombre, propio)
        } else {
            TextosZona02c.t("harness.detalle.el-de-siempre", estado.nombre)
        }
        return FormatoNumeros.unirFrases([TextosZona02c.t("harness.detalle.desconectar-aparte"), elDeSiempre])
    }

    var tono: Color {
        switch self {
        case .porConectar, .sinSuModelo, .perfilCambiado: Estilo.estadoTrabajando
        case .aparte, .enSuLista: Estilo.estadoActivo
        case .sinBoton: Estilo.textoSecundario
        case .principal(.error, _, _): Estilo.estadoError
        case .principal(.listo, .some, _): Estilo.estadoActivo
        case .principal: Estilo.textoSecundario
        }
    }
}

/// Cuáles van arriba y cuáles en «Más programas»: cada uno, en un sitio.
struct RepartoProgramas: Equatable {
    /// También los conectados que ya no están instalados: se pueden desconectar.
    let arriba: [EstadoConexionPersona]
    let otros: [String]

    /// El principal va el primero, esté o no instalado: desde su fila se instala.
    init(_ conexiones: [EstadoConexionPersona]) {
        let principal = conexiones.filter { $0.harness == AperturaPrograma.principal }
        let demas = conexiones.filter { $0.harness != AperturaPrograma.principal }
        arriba = principal + demas.filter { $0.instalado || $0.conectado }
        otros = demas.filter { !$0.instalado && !$0.conectado }.map(\.harness)
    }
}

/// Cuándo no caben el nombre y los botones en la misma línea.
enum FilasPrograma {
    static func apiladas(ancho: CGFloat) -> Bool { ancho < 860 }
}

struct FilaProgramaInstalado<Detalle: View>: View {
    let estado: EstadoConexionPersona
    let situacion: SituacionPrograma
    let abierta: Bool
    /// Los botones van debajo del nombre. Lo decide la lista para todas sus filas, no cada una según lo larga que sea su frase.
    var apilada = false
    /// El alto del nombre y la frase más altos de la lista: con él, todas las filas miden igual.
    var altoNombre: CGFloat = 0
    var alMedirNombre: (CGFloat) -> Void = { _ in }
    /// Sin modelo de chat no hay con qué conectar.
    let puedeConectar: Bool
    let conectar: () -> Void
    let abrir: () -> Void
    let desconectar: () -> Void
    /// Solo la usa el programa principal: los demás se instalan desde «Más programas».
    var instalar: () -> Void = {}
    let alternarDetalle: () -> Void
    @ViewBuilder let detalle: () -> Detalle

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if apilada {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    nombreMedido
                    FlujoBrida(espacio: Estilo.espacioControl) { acciones }
                }
            } else {
                HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                    nombreMedido.frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Estilo.espacioControl) { acciones }.fixedSize()
                }
            }
            if abierta { detalle().padding(.leading, 38 + Estilo.espacioGrupo) }
        }
        .padding(.vertical, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel([estado.nombre, situacion.texto(estado.nombre)].joined(separator: ", "))
    }

    private var nombreMedido: some View {
        nombre
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { alMedirNombre($0) }
            .frame(minHeight: altoNombre)
    }

    private var nombre: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            LogoHarness(id: estado.harness, nombre: estado.nombre)
            VStack(alignment: .leading, spacing: 2) {
                Text(estado.nombre).font(Estilo.mono(15)).foregroundStyle(Estilo.texto).lineLimit(1)
                Text(situacion.texto(estado.nombre)).font(Estilo.descripcion).foregroundStyle(situacion.tono)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func boton(_ clave: String, _ accion: @escaping () -> Void) -> some View {
        Button(TextosZona02c.t(clave), action: accion)
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel("\(TextosZona02c.t(clave)): \(estado.nombre)")
    }

    @ViewBuilder
    private var acciones: some View {
        switch situacion {
        case .porConectar:
            Button(TextosZona02c.t("harness.conectar"), action: conectar)
                .buttonStyle(.bridaPrimario)
                .disabled(!puedeConectar)
                .accessibilityLabel("\(TextosZona02c.t("harness.conectar")): \(estado.nombre)")
                .accessibilityHint(TextosZona02c.t("harness.conectar-ayuda"))
        case let .aparte(_, _, otroModelo, seAbre):
            if seAbre { boton("harness.abrir", abrir) }
            if otroModelo { boton("harness.usar-elegido", conectar).disabled(!puedeConectar) }
            boton("harness.desconectar", desconectar)
        case let .enSuLista(_, otroModelo):
            if otroModelo { boton("harness.usar-elegido", conectar).disabled(!puedeConectar) }
            boton("harness.desconectar", desconectar)
        case .sinSuModelo, .perfilCambiado:
            boton("harness.usar-elegido", conectar).disabled(!puedeConectar)
            boton("harness.desconectar", desconectar)
        case .sinBoton:
            EmptyView()
        case let .principal(paso, modelo, abriendo):
            accionPrincipal(paso, seAbre: modelo != nil && !abriendo)
        }
        Button(TextosZona02c.t(abierta ? "harness.ocultar-detalles" : "harness.detalles"), action: alternarDetalle)
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel("\(TextosZona02c.t(abierta ? "harness.ocultar-detalles" : "harness.detalles")): \(estado.nombre)")
    }

    @ViewBuilder
    private func accionPrincipal(_ paso: PasoPrincipal, seAbre: Bool) -> some View {
        switch paso {
        case let .falta(tamano, _):
            Button(tamano.map { TextosZona02c.t("terminal.instalar-tamano", FormatoNumeros.bytes($0)) } ?? TextosZona02c.t("harness.instalar"),
                   action: instalar)
                .buttonStyle(.bridaPrimario)
                .deshabilitadaPorCondicion(.buscarEnLinea)
        case .instalando:
            BarraPieza(fraccion: paso.fraccion)
        case .error:
            Button(TextosZona02d.t("piezas.reintentar"), action: instalar)
                .buttonStyle(.bridaPrimario)
                .deshabilitadaPorCondicion(.buscarEnLinea)
        case .listo:
            Button(TextosZona02c.t("harness.abrir"), action: abrir)
                .buttonStyle(.bridaPrimario)
                .disabled(!seAbre)
                .accessibilityLabel("\(TextosZona02c.t("harness.abrir")): \(estado.nombre)")
        }
    }
}
