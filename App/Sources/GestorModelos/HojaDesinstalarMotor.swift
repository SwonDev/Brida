//
//  HojaDesinstalarMotor.swift — desinstalar un motor y volver a instalarlo
//
//  Antes de confirmar se ve cuánto libera, qué modelos lo usan y con qué motor seguirían. Lo desinstalado se
//  queda en la lista con su tamaño, para poder instalarlo otra vez.
//

import GestorModelosCore
import SwiftUI

/// En el detalle de un motor: quitarlo, por qué no se puede, que está esperando o cómo volver a tenerlo.
struct DesinstalarMotorVista: View {
    let fila: FilaMotor
    let instalar: () -> Void
    @Environment(AlmacenApp.self) private var almacen
    @State private var desinstalacion = AlmacenDesinstalarMotor()
    @State private var mostrandoHoja = false

    var body: some View {
        contenido
            .hojaBrida(isPresented: $mostrandoHoja,
                       titulo: TextosZona02d.t("espacio.desinstalar-de", nombre), anchoMaximo: 560) {
                HojaDesinstalarMotor(desinstalacion: desinstalacion, nombre: nombre)
            }
            .onChange(of: mostrandoHoja) { _, abierta in
                if !abierta, desinstalacion.resultado != nil { releer() }
            }
    }

    private var nombre: String { PresentacionEvento.motorPresentado(fila.id) ?? fila.id }

    @ViewBuilder
    private var contenido: some View {
        if let quitado = fila.desinstalado {
            if quitado.esperando { espera } else { vuelta(quitado) }
        } else if fila.desinstalable {
            Button(TextosZona02d.t("espacio.desinstalar")) {
                mostrandoHoja = true
                Task { await desinstalacion.preparar(fila.id) }
            }
            .buttonStyle(.bridaSecundario)
            .accessibilityLabel(TextosZona02d.t("espacio.desinstalar-de", nombre))
        } else if let motivo = fila.motivoNoDesinstalable {
            nota(TextosZona02d.t("voz.texto-2", TextosZona02d.t("espacio.hoja-error"), motivo))
        }
    }

    private var espera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            nota(TextosZona02d.t("espacio.esperando"))
            Button(TextosZona02d.t("espacio.dejarlo")) {
                Task { if await desinstalacion.dejarInstalado(fila.id) { releer() } }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(desinstalacion.anulando != nil)
            if let error = desinstalacion.errorAnular { avisoError(error.causa) }
        }
    }

    private func vuelta(_ quitado: DesinstalacionMotor) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            nota(quitado.fecha.map { TextosZona02d.t("espacio.lo-desinstalaste", FormatoNumeros.fecha(texto: $0)) }
                 ?? TextosZona02d.t("espacio.no-vuelve-solo"))
            if fila.instalable == true, quitado.terminado {
                Button(TextosEspacio.instalar(bytes: quitado.bytes), action: instalar)
                    .buttonStyle(.bridaSecundario)
                    .deshabilitadaPorCondicion(.instalarMotor)
                    .accessibilityLabel(TextosZona02d.t("motores.novedades.ver-propuesta-de", nombre))
            }
        }
    }

    private func nota(_ texto: String) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
    }

    private func avisoError(_ texto: String) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError).fixedSize(horizontal: false, vertical: true)
    }

    private func releer() {
        Task {
            await almacen.cargarMotores()
            await almacen.cargarInventario()
        }
    }
}

struct HojaDesinstalarMotor: View {
    let desinstalacion: AlmacenDesinstalarMotor
    let nombre: String
    @Environment(\.cerrarBrida) private var cerrar

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            switch desinstalacion.fase {
            case .leyendo:
                EstadoCargando(seccion: TextosZona02d.t("espacio.hoja-cargando"), forma: .lineas)
            case .fallo(let causa):
                EstadoSinDatos(titulo: TextosZona02d.t("espacio.hoja-error"), causa: causa, esError: true) {
                    guard let motor = desinstalacion.motor else { return }
                    Task { await desinstalacion.preparar(motor) }
                }
            case .preparado, .desinstalando:
                if let previa = desinstalacion.previa { resumen(previa) }
            case .terminado:
                if let resultado = desinstalacion.resultado { final(resultado) }
            }
            acciones
        }
        .padding(Estilo.margenContenido)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func resumen(_ previa: RespuestaDesinstalarMotor) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FilaClaveValor(TextosZona02d.t("espacio.libera"),
                           previa.bytes.map(FormatoNumeros.bytes) ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 132)
            FilaClaveValor(TextosZona02d.t("espacio.ultimo-uso"),
                           TextosEspacio.fecha(previa.ultimoUso) ?? TextosZona02d.t("espacio.uso-sin-registro"), anchoClave: 132)
        }
        ReglaBrida()
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02d.t("espacio.modelos-que-lo-usan"))
            let modelos = previa.modelos ?? []
            if modelos.isEmpty {
                parrafo(TextosZona02d.t("espacio.ningun-modelo"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) { ForEach(modelos) { filaModelo($0) } }
                }
                .barrasEnMargenBrida()
                .frame(maxHeight: 200)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        if let pierde = previa.dejaDePoderse, !pierde.isEmpty {
            aviso(TextosZona02d.t("espacio.deja-de-poderse", TextosZona02d.lista(pierde)))
        }
        if previa.enUso == true { aviso(TextosZona02d.t("espacio.en-uso")) }
        if let propias = TextosEspacio.seQueda(previa) { parrafo(propias) }
        parrafo(TextosZona02d.t("espacio.se-conserva"))
    }

    private func filaModelo(_ modelo: ModeloAlDesinstalar) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(PresentacionEvento.nombreDeModelo(nombre: modelo.nombre, id: modelo.id))
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).fixedSize(horizontal: false, vertical: true)
            Text(modelo.motorDespues.map {
                TextosZona02d.t("espacio.seguira-con", modelo.nombreMotorDespues ?? PresentacionEvento.motorPresentado($0) ?? $0)
            } ?? TextosZona02d.t("espacio.se-queda-sin"))
                .font(Estilo.ayuda)
                .foregroundStyle(modelo.motorDespues == nil ? Estilo.estadoTrabajando : Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func aviso(_ texto: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
            Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func parrafo(_ texto: String) -> some View {
        Text(texto).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).fixedSize(horizontal: false, vertical: true)
    }

    private func final(_ resultado: RespuestaDesinstalarMotor) -> some View {
        Text(resultado.estado == "esperando" ? TextosZona02d.t("espacio.en-uso")
             : resultado.liberados.map { TextosZona02d.t("espacio.desinstalado", FormatoNumeros.bytes($0)) }
                ?? TextosZona02d.t("espacio.desinstalado-sin-medida"))
            .font(Estilo.cuerpo).foregroundStyle(Estilo.texto).fixedSize(horizontal: false, vertical: true)
    }

    private var acciones: some View {
        HStack(spacing: Estilo.espacioControl) {
            Spacer(minLength: 0)
            Button(desinstalacion.fase == .terminado ? TextosZona02d.t("comun.cerrar") : TextosZona02d.t("comun.cancelar"),
                   role: .cancel) { cerrar() }
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut(.cancelAction)
            if let huella = desinstalacion.previa?.confirmacion?.huella,
               desinstalacion.fase == .preparado || desinstalacion.fase == .desinstalando {
                Button(desinstalacion.fase == .desinstalando ? TextosZona02d.t("espacio.desinstalando")
                                                            : TextosZona02d.t("espacio.desinstalar")) {
                    Task {
                        await desinstalacion.desinstalar(confirmacion: .trasClicExplicito(
                            accion: AccionFirmableBrida.motorDesinstalar.rawValue, huella: huella))
                    }
                }
                .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                .disabled(desinstalacion.fase == .desinstalando)
            }
        }
    }
}

/// Un clic abre la propuesta del motor que falta, con su tamaño si se sabe.
struct BotonInstalarMotor: View {
    let motor: String
    var bytes: Int64?
    /// Se llama al terminar de instalarlo y al cerrar la hoja de una instalación lanzada.
    let alInstalar: () -> Void
    @State private var instalacion = AlmacenInstalacionMotor()
    @State private var mostrandoHoja = false
    @State private var lanzada = false

    var body: some View {
        Button(TextosEspacio.instalar(bytes: bytes)) {
            mostrandoHoja = true
            Task { await instalacion.preparar(motor) }
        }
        .buttonStyle(.bridaSecundario)
        .deshabilitadaPorCondicion(.instalarMotor)
        .accessibilityLabel(TextosZona02d.t("motores.novedades.ver-propuesta-de", PresentacionEvento.motorPresentado(motor) ?? motor))
        .hojaBrida(isPresented: $mostrandoHoja, titulo: TextosZona02a.t("ejecucion.instalar-motor")) {
            InstalacionMotorVista(instalacion: instalacion, avisos: [])
        }
        .onChange(of: instalacion.job?.estado) { _, estado in
            if estado != nil { lanzada = true }
            if estado == "completado" { alInstalar() }
        }
        // Cerrar la hoja no para la instalación: puede haber terminado sin que nadie la mirara.
        .onChange(of: mostrandoHoja) { _, abierta in
            guard !abierta, lanzada else { return }
            lanzada = false
            alInstalar()
        }
        .onDisappear { instalacion.detenerObservador() }
    }
}

enum TextosEspacio {
    static func instalar(bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return TextosZona02d.t("comun.instalar") }
        return TextosZona02d.t("espacio.instalar-tamano", FormatoNumeros.bytes(bytes))
    }

    /// Lo que hay en su carpeta y no se borra, porque no lo puso Brida.
    static func seQueda(_ previa: RespuestaDesinstalarMotor) -> String? {
        guard let carpetas = previa.seQueda, !carpetas.isEmpty else { return nil }
        return TextosZona02d.t("espacio.se-queda", TextosZona02d.lista(carpetas))
    }

    static func fecha(_ segundos: Double?) -> String? {
        segundos.map { FormatoNumeros.dia(Date(timeIntervalSince1970: $0)) }
    }
}
