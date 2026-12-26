//
//  PanelLoteDescarga.swift — qué falta, cuánto ocupa y con qué condiciones, y su descarga
//
//  Va dentro del panel que ofrece el modelo: no dibuja marco propio.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct PanelLoteDescarga: View {
    let almacen: AlmacenLoteDescarga
    /// Empieza sin pulsar nada, si cabe y ninguna pieza pide aceptar condiciones ni limita su uso.
    var sola = false
    /// Al terminar la descarga, para que la pantalla vuelva a leer su inventario.
    var alCompletar: () -> Void = {}
    @FocusState private var focoTrabajo: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            estado
            if let aviso = almacen.respuesta?.aviso, almacen.falta {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando)
                    Text(verbatim: aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Lo que se va a instalar, con su versión y su origen: es justo lo que aprueba el botón.
            if almacen.respuesta?.motorFalta != nil, let motor = almacen.motorPropuesto, let id = motor.motor {
                Text(TextosZona02c.t("lote.motor-origen", AlmacenLoteDescarga.nombre(motor: id), motor.version ?? "", motor.origenOficial ?? ""))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(licencias, id: \.licencia) { condicion in
                FilaCondicionLote(condicion: condicion)
            }
            if !almacen.trabajos.isEmpty {
                SeccionDescargas(titulo: TextosZona02c.t("b29.descargas-componentes")) {
                    ForEach(almacen.trabajos) { trabajo in
                        FilaDescarga(descarga: trabajo.comoDescarga, velocidad: nil, seleccionada: false,
                                     focoTrabajo: $focoTrabajo, seleccionar: {},
                                     reintentar: { Task { await almacen.comprobar() } })
                    }
                }
            }
        }
        .task(id: almacen.lote) {
#if !BRIDA_SIN_CAPTURAS
            if ArgumentosCaptura.esCaptura { return }
#endif
            await almacen.comprobar()
            if sola, almacen.puedeEmpezarSola { await almacen.descargar() }
        }
        .onChange(of: almacen.completo) { _, completo in if completo { alCompletar() } }
        .accessibilityElement(children: .contain)
    }

    private func loQueFalta(_ respuesta: RespuestaComponentes) -> String {
        let bytes = FormatoNumeros.bytes(respuesta.bytes)
        guard let motor = respuesta.motorFalta.map(AlmacenLoteDescarga.nombre(motor:)) else { return TextosZona02c.t("lote.falta", bytes) }
        return respuesta.faltan.isEmpty ? TextosZona02c.t("lote.falta-motor", motor) : TextosZona02c.t("lote.falta-con-motor", bytes, motor)
    }

    /// Dos piezas con la misma licencia se dicen una vez.
    private var licencias: [CondicionLote] {
        var vistas: Set<String> = []
        return (almacen.respuesta?.condiciones ?? []).filter { vistas.insert($0.licencia).inserted }
    }

    @ViewBuilder private var estado: some View {
        if let error = almacen.error {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(ErrorLegible.legible(error)).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02c.t("comun.reintentar")) { Task { await almacen.comprobar() } }
                    .buttonStyle(.bridaSecundario)
            }
        } else if almacen.completo {
            InsigniaBrida(TextosZona02c.t("lote.listo"), tono: .activo)
        } else if let respuesta = almacen.respuesta, !almacen.descargando {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(loQueFalta(respuesta))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Estilo.espacioControl)
                Button(TextosZona02c.t("lote.descargar")) { Task { await almacen.descargar() } }
                    .buttonStyle(.bridaPrimario)
                    .disabled(!almacen.sePuedeDescargar)
                    .tooltipBrida(TextosZona02c.t("b29.descargar-tooltip"))
            }
        } else if almacen.instalandoMotor, let motor = almacen.respuesta?.motorFalta {
            Text(TextosZona02c.t("lote.instalando-motor", AlmacenLoteDescarga.nombre(motor: motor))).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        } else if !almacen.descargando {
            Text(TextosZona02c.t("lote.comprobando")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
    }
}

/// Licencia, si permite uso comercial y, cuando hace falta, dónde aceptar las condiciones.
struct FilaCondicionLote: View {
    let condicion: CondicionLote

    var body: some View {
        // Si el botón no cabe entero junto al texto, baja: ni se corta ni aprieta la licencia.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                texto.fixedSize()
                Spacer(minLength: Estilo.espacioControl)
                botones
            }
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                texto.fixedSize(horizontal: false, vertical: true)
                FlujoBrida(espacio: Estilo.espacioControl) { botones }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var texto: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(verbatim: condicion.licencia).font(Estilo.ayuda).foregroundStyle(Estilo.texto)
            Text(uso).font(Estilo.ayuda)
                .foregroundStyle(condicion.usoComercial == .no ? Estilo.estadoTrabajando : Estilo.textoSecundario)
            if condicion.acceso {
                Text(TextosZona02c.t("lote.acceso")).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            if let aviso = condicion.aviso, !aviso.isEmpty {
                Text(verbatim: aviso).font(Estilo.ayuda)
                    .foregroundStyle(condicion.permitidoEnRegion == true ? Estilo.textoSecundario : Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var botones: some View {
        if condicion.acceso, let url = condicion.paginaRepo {
            Button(TextosZona02c.t("descargas.abrir-en-hf")) { NSWorkspace.shared.open(url) }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
        }
        if let url = condicion.urlLicencia, !condicion.acceso || url != condicion.paginaRepo {
            Button(TextosZona02c.t("descargas.ver-licencia")) { NSWorkspace.shared.open(url) }
                .buttonStyle(.bridaSecundario)
                .fixedSize()
                .accessibilityHint(TextosZona02c.t("descargas.ver-licencia-hint"))
        }
    }

    private var uso: String {
        switch condicion.usoComercial {
        case .libre: TextosZona02c.t("lote.uso.libre")
        case .conLimite: TextosZona02c.t("lote.uso.con-limite")
        case .no: TextosZona02c.t("lote.uso.no")
        case .desconocido: TextosZona02c.t("lote.uso.desconocido")
        }
    }
}
