//
//  EjecucionModeloFicha.swift — en la ficha: si el modelo se puede ejecutar, con qué y por qué no
//

import GestorModelosCore
import SwiftUI

struct EjecucionModeloFicha: View {
    let ejecucion: ModeloEjecutable?
    /// El mismo modelo en otros repositorios del disco.
    var copias: [ModeloEjecutable] = []
    let cliente: BackendCliente
    let firmador: any FirmadorConfirmacionesBrida
    /// La ficha cambia cuando se instala el motor o se permite el código: se vuelve a leer el inventario.
    let alCambiar: () -> Void
    /// Abre el plan de descarga de un repositorio.
    var descargar: ((String) -> Void)?
    /// El modelo de la ficha es solo un repositorio de la caché: se borra desde aquí, como sus otras copias.
    var seBorraDesdeAqui = false

    @State private var almacen: AlmacenEjecucionModelo?
    @State private var mostrandoEjecucion = false
    @State private var instalacion = AlmacenInstalacionMotor()
    @State private var mostrandoInstalacion = false
    @State private var loteAbierto: LotePorCompletar?
    @State private var porBorrar: RepositorioPorBorrar?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            RotuloDeBloque(TextosZona02a.t("ejecucion.ficha.etiqueta"))
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(PresentacionEjecucion.titular(ejecucion))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if ejecucion != nil {
                    InsigniaBrida(PresentacionEjecucion.insignia(ejecucion).texto,
                                  tono: PresentacionEjecucion.insignia(ejecucion).tono)
                }
            }
            .accessibilityElement(children: .combine)
            if let motivo = PresentacionEjecucion.motivo(ejecucion) {
                Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let ejecucion {
                FlujoBrida(espacio: Estilo.espacioControl) {
                    accion(ejecucion)
                    if seBorraDesdeAqui { botonBorrar(ejecucion) }
                }
            }
            if !copias.isEmpty { otrasCopias }
        }
        .onChange(of: ejecucion?.repo) { almacen = nil }
        .onDisappear { instalacion.detenerObservador() }
        .hojaBrida(isPresented: $mostrandoEjecucion, titulo: TextosZona02a.t("ejecucion.titulo")) {
            if let almacen { VistaEjecucionModelo(almacen: almacen) }
        }
        .hojaBrida(isPresented: $mostrandoInstalacion, titulo: TextosZona02a.t("ejecucion.instalar-motor")) {
            InstalacionMotorVista(instalacion: instalacion, avisos: [])
        }
        .hojaBrida(item: $porBorrar, titulo: TextosZona02d.t("espacio.borrar-titulo")) { elegido in
            BorrarDelDiscoVista(repo: elegido.repo, cliente: cliente, firmador: firmador, alBorrar: alCambiar)
        }
        .hojaBrida(item: $loteAbierto, titulo: TextosZona02a.t("ejecucion.completar.titulo")) { elegido in
            PanelLoteDescarga(almacen: .compartido(elegido.id), alCompletar: alCambiar)
        }
        .onChange(of: mostrandoEjecucion) { if !mostrandoEjecucion { alCambiar() } }
        .onChange(of: mostrandoInstalacion) { if !mostrandoInstalacion { alCambiar() } }
    }

    private var otrasCopias: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            EtiquetaBrida(TextosZona02a.t("ejecucion.otras-copias"))
            ForEach(copias, id: \.repo) { copia in
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    Text(Self.descripcion(copia))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .tooltipBrida(copia.repo)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    accion(copia)
                    if copia.pieza?.de.isEmpty ?? true { botonBorrar(copia) }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    /// «Muse Glimmer 1.5 30B · meta-models · No es un modelo: acelera las respuestas de otro». La ruta, en la ayuda.
    static func descripcion(_ copia: ModeloEjecutable) -> String {
        let autor = copia.repo.split(separator: "/").dropLast().first.map(String.init)
        return [NombreModelo.visible(copia.repo).nombre, autor, PresentacionEjecucion.motivo(copia)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func accion(_ ejecucion: ModeloEjecutable) -> some View {
        switch PresentacionEjecucion.accion(ejecucion) {
        case .abrir(let rotulo):
            boton(rotulo, ejecucion) { abrir(ejecucion.repo) }
        case .instalar(let motor):
            boton(TextosZona02a.t("ejecucion.instalar", motor.nombre), ejecucion) {
                mostrandoInstalacion = true
                Task { await instalacion.preparar(motor.id) }
            }
        case .completar(let lote):
            boton(TextosZona02a.t("ejecucion.completar"), ejecucion) { loteAbierto = LotePorCompletar(id: lote) }
        case .descargar:
            if let descargar { boton(TextosZona02a.t("ejecucion.descargar"), ejecucion) { descargar(ejecucion.repo) } }
        case nil:
            EmptyView()
        }
    }

    private func botonBorrar(_ ejecucion: ModeloEjecutable) -> some View {
        Button(TextosZona02d.t("inventario.eliminar-del-disco")) { porBorrar = RepositorioPorBorrar(repo: ejecucion.repo) }
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .accessibilityLabel("\(TextosZona02d.t("inventario.eliminar-del-disco")): \(ejecucion.repo)")
    }

    private func boton(_ rotulo: String, _ ejecucion: ModeloEjecutable, accion: @escaping () -> Void) -> some View {
        Button(rotulo, action: accion)
            .buttonStyle(.bridaSecundario)
            .fixedSize()
            .accessibilityLabel(copias.isEmpty ? rotulo : "\(rotulo): \(ejecucion.repo)")
    }

    private func abrir(_ repo: String) {
        if almacen?.repo != repo {
            almacen = AlmacenEjecucionModelo(repo: repo, cliente: cliente, firmador: firmador)
        }
        mostrandoEjecucion = true
    }
}

/// La descarga conjunta abierta en una hoja.
struct LotePorCompletar: Identifiable, Equatable {
    let id: String
}

/// Lo que la ficha dice de cada estado. Sin vista, para poder probarlo.
enum PresentacionEjecucion {
    enum Accion: Equatable {
        case abrir(String), instalar(MotorEjecucion), descargar
        /// Lo carga una función de Brida: se trae solo lo que le falta, y no el repositorio entero.
        case completar(String)
    }

    /// Lo que se puede hacer con él; nil si nada. Vale igual para el modelo de la ficha y para sus otras copias.
    static func accion(_ ejecucion: ModeloEjecutable) -> Accion? {
        if let lote = ejecucion.lote { return .completar(lote) }
        return switch ejecucion.estado {
        case .lista: .abrir(TextosZona02a.t("ejecucion.abrir"))
        case .faltaAutorizacion: .abrir(TextosZona02a.t("ejecucion.revisar-codigo"))
        case .cuarentena: .abrir(TextosZona02a.t("ejecucion.revisar-cuarentena"))
        case .faltaMotor: ejecucion.motor.map(Accion.instalar)
        case .faltanPesos: .descargar
        case .motorHabitual, .noCompatible, .pieza, .sinComprobar: nil
        }
    }

    static func titular(_ ejecucion: ModeloEjecutable?) -> String {
        guard let ejecucion else { return TextosZona02a.t("ejecucion.ficha.sin-dato") }
        guard ejecucion.ejecutable, let motor = ejecucion.motor else {
            return TextosZona02a.t("ejecucion.ficha.no-se-puede")
        }
        return TextosZona02a.t("ejecucion.ficha.con", motor.nombre)
    }

    static func motivo(_ ejecucion: ModeloEjecutable?) -> String? {
        // El que usa una función de Brida dice para qué sirve también cuando no le falta nada.
        guard let ejecucion, !ejecucion.ejecutable || ejecucion.motivo != nil else { return nil }
        if let motivo = ejecucion.motivo { return motivo }
        guard ejecucion.estado == .faltaMotor, let motor = ejecucion.motor else {
            return TextosZona02a.t("ejecucion.no-disponible")
        }
        return TextosZona02a.t("ejecucion.motor-no-instalado", motor.nombre)
    }

    static func insignia(_ ejecucion: ModeloEjecutable?) -> (texto: String, tono: InsigniaBrida.Tono) {
        switch ejecucion?.estado {
        case nil: (TextosZona02a.t("ejecucion.insignia.sin-dato"), .desconocido)
        case .lista?, .motorHabitual?: (TextosZona02a.t("ejecucion.insignia.lista"), .activo)
        case .faltaMotor?: (TextosZona02a.t("ejecucion.insignia.falta-motor"), .bloqueado)
        case .faltanPesos?: (TextosZona02a.t("ejecucion.insignia.faltan-pesos"), .bloqueado)
        case .faltaAutorizacion?: (TextosZona02a.t("ejecucion.insignia.falta-permiso"), .bloqueado)
        case .cuarentena?: (TextosZona02a.t("ejecucion.insignia.cuarentena"), .error)
        case .noCompatible?: (TextosZona02a.t("ejecucion.insignia.no-compatible"), .desconocido)
        case .sinComprobar?: (TextosZona02a.t("ejecucion.insignia.sin-comprobar"), .desconocido)
        case .pieza?: (TextosZona02a.t("ejecucion.insignia.pieza"), .desconocido)
        }
    }
}
