//
//  VistaCuentas.swift — cuentas HF/Civitai
//
//  Estado vinculada/NO vinculada, usuario y fecha de vinculación. El token
//  NUNCA se muestra, se persiste ni se registra: solo viaja por stdin dentro
//  de la llamada a vincular, y se limpia de la vista al final. Sin sondeos:
//  la cuenta se relee al entrar, con «Actualizar» y tras cada acción.
//
import AppKit
import GestorModelosCore
import SwiftUI

struct VistaCuentas: View {
    @Environment(AlmacenApp.self) private var almacen
    @State private var tokenHF: String = ""
    @State private var tokenCivitai: String = ""
    @State private var conflicto: Proveedor?
    /// Cuenta vinculada cuyo token se va a sustituir desde la propia fila.
    @State private var cambiando: Proveedor?
    /// Hoja de detalle de un proveedor (estado, almacenamiento y acciones).
    @State private var detalleProveedor: ProveedorDetalle?

    var body: some View {
        ContenedorSeccion {
            PorPiezas(espacio: Estilo.espacioTarjeta) {
                contenido
            }
        }
        .cabeceraBrida(
            subtitulo: TextosZona02c.t("cuentas.subtitulo"),
            marca: almacen.cuentas.marca
        )
        .task { await LecturaAlEntrar.cuentas(almacen) }
        .hojaBrida(item: $detalleProveedor, titulo: TextosZona02c.t("cuentas.detalle-titulo")) { seleccion in
            let proveedor = seleccion.proveedor
            HojaDetalleCuenta(
                almacen: almacen,
                proveedor: proveedor,
                alCambiar: {
                    detalleProveedor = nil
                    cambiando = proveedor
                },
                alDesvincular: {
                    detalleProveedor = nil
                    conflicto = proveedor
                }
            )
        }
        .dialogoBrida(
            TextosZona02c.t("cuentas.desvincular-titulo"),
            isPresented: Binding(
                get: { conflicto != nil },
                set: { if !$0 { conflicto = nil } }
            ),
            mensaje: TextosZona02c.t("cuentas.desvincular-mensaje"),
            confirmar: AccionDialogoBrida(
                titulo: conflicto.map { TextosZona02c.t("cuentas.desvincular-proveedor", $0.etiqueta) } ?? TextosZona02c.t("cuentas.desvincular"),
                destructiva: true
            ) {
                if let proveedor = conflicto {
                    Task { await almacen.desvincularCuenta(proveedor: proveedor) }
                }
                conflicto = nil
            }
        )
    }

    // MARK: - Contenido

    @ViewBuilder
    private var contenido: some View {
        switch almacen.cuentas.fase {
        case .cargando:
            EstadoCargando(seccion: TextosZona02c.t("cuentas.cargando"), forma: .tablaColumnas,
                           columnas: { _ in ColumnasEsqueleto.desde(Self.columnasCuentas) })
        case .error(let motivo):
            EstadoSinDatos(
                titulo: TextosZona02c.t("cuentas.error-titulo"),
                causa: motivo,
                esError: true
            ) { Task { await almacen.cargarCuentas() } }.centrado()
        case .vacio:
            EstadoSinDatos(
                titulo: TextosVacioSeccion.cuentas.titulo,
                causa: TextosVacioSeccion.cuentas.causa,
                esError: false
            ) { Task { await almacen.cargarCuentas() } }.centrado().conIcono(TextosVacioSeccion.cuentas.icono)
        case .listo, .obsoleto:
            if almacen.cuentas.fase == .obsoleto, let marca = almacen.cuentas.marca {
                AvisoObsoletoBarra(marca: marca)
            }
            avisosRespaldo
            PanelBrida(titulo: TextosZona02c.t("cuentas.panel-titulo"),
                       detalle: TextosZona02c.t("cuentas.panel-detalle")) {
                VStack(alignment: .leading, spacing: 0) {
                    CabeceraTablaBrida(tabla: "cuentas", columnas: Self.columnasCuentas)
                    ReglaBrida()
                    ForEach([Proveedor.hf, .civitai], id: \.rawValue) { proveedor in
                        filaCuenta(proveedor, columnas: Self.columnasCuentas)
                        if proveedor != .civitai { ReglaBrida() }
                    }
                }
                .espacioTablaBrida("cuentas")
            }
            .opacity(almacen.cuentas.fase == .obsoleto ? AtenuacionObsoleta.opacidad : 1)
            .saturation(almacen.cuentas.fase == .obsoleto ? AtenuacionObsoleta.saturacion : 1)
            .disabled(almacen.cuentas.fase == .obsoleto)
            mensaje
        }
    }

    /// CRED-AVISO: si el archivo de secretos aún entrega una clave, decirlo antes de la tabla y
    /// ofrecer abrirlo en Finder. Brida nunca edita ni borra ese archivo.
    @ViewBuilder
    private var avisosRespaldo: some View {
        let estados = [Proveedor.hf, .civitai].compactMap { proveedor -> EstadoCuentaAjustes? in
            let estado = EstadoCuentaAjustes(
                proveedor: proveedor, cuenta: almacen.cuentas.valor?.cuenta(proveedor)
            )
            return estado.respaldoActivo ? estado : nil
        }
        if !estados.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                ForEach(estados, id: \.proveedor.rawValue) { estado in
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        IconoPixel(.aviso)
                            .foregroundStyle(Estilo.estadoTrabajando)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            Text(estado.avisoRespaldo ?? "")
                                .font(Estilo.cuerpo)
                                .foregroundStyle(Estilo.textoCuerpo)
                                .fixedSize(horizontal: false, vertical: true)
                            if estado.puedeMostrarArchivo, let archivo = estado.archivoSecretos {
                                Button(TextosZona02c.t("cuentas.mostrar-secretos-finder")) {
                                    NSWorkspace.shared.activateFileViewerSelecting(
                                        [URL(fileURLWithPath: archivo)]
                                    )
                                }
                                .buttonStyle(.bridaSecundario)
                                .accessibilityLabel(
                                    TextosZona02c.t("cuentas.mostrar-secretos-finder-accesible", estado.proveedor.etiqueta)
                                )
                            }
                        }
                        Spacer(minLength: Estilo.espacioMicro)
                    }
                    .padding(Estilo.espacioGrupo)
                    .background(Estilo.relleno, in: Estilo.forma(.panel))
                    .overlay { Estilo.forma(.panel).strokeBorder(Estilo.estadoTrabajando, lineWidth: 1) }
                    .accessibilityElement(children: .contain)
                }
            }
        }
    }

    /// Columnas de la lista de cuentas: el encabezado y cada fila leen esta especificación.
    static var columnasCuentas: [ColumnaTabla<ColumnaCuenta>] {
        [
            ColumnaTabla(.cuenta, TextosZona02c.t("cuentas.columna-cuenta"), ancho: .fijo(104)),
            ColumnaTabla(.estado, TextosZona02c.t("cuentas.columna-estado"), ancho: .flexible(minimo: 160, maximo: 200)),
            ColumnaTabla(.usuario, TextosZona02c.t("cuentas.columna-usuario"), ancho: .flexible(minimo: 120)),
            ColumnaTabla(.accion, "", ancho: .fijo(192), alineacion: .fin),
        ]
    }

    nonisolated enum ColumnaCuenta: Hashable, Sendable { case cuenta, estado, usuario, accion }

    private func filaCuenta(_ proveedor: Proveedor, columnas: [ColumnaTabla<ColumnaCuenta>]) -> some View {
        let cuenta = almacen.cuentas.valor?.cuenta(proveedor)
        let estadoCuenta = EstadoCuentaAjustes(proveedor: proveedor, cuenta: cuenta)
        let vinculada = estadoCuenta.vinculada
        let pidiendoToken = !vinculada || cambiando == proveedor
        let token = proveedor == .hf ? $tokenHF : $tokenCivitai
        let vinculando = almacen.proveedorEnVinculacion == proveedor.etiqueta
        let desvinculando = almacen.proveedorEnDesvinculacion == proveedor.etiqueta
        let ocupada = almacen.proveedorEnVinculacion != nil || almacen.proveedorEnDesvinculacion != nil
        return FilaTablaBrida(tabla: "cuentas", columnas: columnas) { columna in
            switch columna.clave {
            case .cuenta:
                Text(proveedor.etiqueta)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .medirContenidoTabla()
            case .estado:
                if vinculando || desvinculando {
                    InsigniaBrida(
                        TextosZona02c.t(vinculando ? "cuentas.vinculando" : "cuentas.desvinculando"),
                        tono: .trabajando
                    ).medirContenidoTabla()
                } else {
                    switch estadoCuenta.origen {
                    case .llavero:
                        InsigniaBrida(TextosZona02c.t("cuentas.insignia-llavero"), tono: .activo).medirContenidoTabla()
                    case .archivo:
                        InsigniaBrida(TextosZona02c.t("cuentas.insignia-archivo"), tono: .aviso).medirContenidoTabla()
                    case .sinClave:
                        Text(TextosZona02c.t("cuentas.sin-clave"))
                            .font(Estilo.mono(12))
                            .foregroundStyle(Estilo.textoSecundario)
                            .medirContenidoTabla()
                    }
                }
            case .usuario:
                Group {
                    if pidiendoToken {
                        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                            CampoTextoBrida(vinculada ? TextosZona02c.t("cuentas.pega-token-nuevo") : TextosZona02c.t("cuentas.pega-token"),
                                            texto: token, seguro: true)
                                .accessibilityLabel(TextosZona02c.t("cuentas.token-accesible", proveedor.etiqueta))
                            if vinculada {
                                Text(TextosZona02c.t("cuentas.validacion-nueva"))
                                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(cuenta?.usuario ?? TextosZona02c.t("cuentas.usuario-sin-dato"))
                                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).lineLimit(1)
                                .tooltipBrida(cuenta?.usuario ?? TextosZona02c.t("cuentas.usuario-sin-dato"))
                            Text(TextosZona02c.t("cuentas.vinculada-el", FormatoNumeros.fecha(texto: cuenta?.fecha)))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            if let resultado = almacen.comprobacionesCuenta[proveedor], vinculada {
                                Text(resultado.resumen)
                                    .font(Estilo.procedencia)
                                    .foregroundStyle(resultado.esError ? Estilo.estadoError : Estilo.textoSecundario)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .medirContenidoTabla()
                .frame(maxWidth: .infinity, alignment: .leading)
            case .accion:
                Group {
                    if pidiendoToken {
                        HStack(spacing: Estilo.espacioMicro) {
                            if vinculada {
                                Button(TextosZona02c.t("comun.cancelar")) { cambiando = nil; token.wrappedValue = "" }
                                    .buttonStyle(.bridaSecundario)
                                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            } else {
                                Button(TextosZona02c.t("cuentas.detalle")) { detalleProveedor = ProveedorDetalle(proveedor: proveedor) }
                                    .buttonStyle(.bridaSecundario)
                                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                    .accessibilityLabel(TextosZona02c.t("cuentas.ver-detalle-accesible", proveedor.etiqueta))
                            }
                            Button(vinculando
                                   ? TextosZona02c.t("cuentas.vinculando")
                                   : TextosZona02c.t(vinculada ? "cuentas.cambiar" : "cuentas.vincular")) {
                                vincular(proveedor, token: token)
                            }
                                .buttonStyle(.bridaPrimario)
                                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                .disabled(token.wrappedValue.isEmpty || ocupada)
                        }
                    } else {
                        HStack(spacing: Estilo.espacioControl) {
                            botonComprobar(proveedor)
                            MenuAccionesBrida(TextosZona02d.t("comun.mas"), acciones: [
                                AccionMenuBrida(titulo: TextosZona02c.t("cuentas.detalle")) {
                                    detalleProveedor = ProveedorDetalle(proveedor: proveedor)
                                },
                                AccionMenuBrida(titulo: TextosZona02c.t("cuentas.cambiar-cuenta"),
                                                habilitada: !ocupada,
                                                identificador: "b4.cuentas.cambiar.\(proveedor.rawValue)") { cambiando = proveedor },
                                AccionMenuBrida(titulo: TextosZona02c.t("cuentas.desvincular"), destructiva: true,
                                                habilitada: !ocupada,
                                                identificador: "b4.cuentas.desvincular.\(proveedor.rawValue)") { conflicto = proveedor },
                            ], alinearMenuDerecha: true)
                            .accessibilityLabel(TextosZona02c.t("cuentas.mas-accesible", proveedor.etiqueta))
                        }
                    }
                }
                .medirContenidoTabla()
            }
        }
        .environment(\.identidadFilaTabla, proveedor.rawValue)
        .accessibilityElement(children: .contain)
    }

    /// «Comprobar» pregunta al proveedor si la clave sigue valiendo, sin mostrarla.
    private func botonComprobar(_ proveedor: Proveedor) -> some View {
        Button(almacen.comprobandoCuenta == proveedor ? TextosZona02c.t("cuentas.comprobando") : TextosZona02c.t("cuentas.comprobar")) {
            Task { await almacen.comprobarCuenta(proveedor: proveedor) }
        }
        .buttonStyle(.bridaSecundario)
        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
        .disabled(almacen.comprobandoCuenta != nil)
        .accessibilityLabel(TextosZona02c.t("cuentas.comprobar-accesible", proveedor.etiqueta))
        .accessibilityIdentifier("b4.cuentas.comprobar.\(proveedor.rawValue)")
    }

    /// Vincula o sustituye la cuenta. Al cambiar, primero se valida y vincula
    /// el token nuevo; si falla, la cuenta anterior sigue activa en el Llavero.
    private func vincular(_ proveedor: Proveedor, token: Binding<String>) {
        let valor = token.wrappedValue
        token.wrappedValue = ""
        let esCambio = cambiando == proveedor
        cambiando = nil
        Task {
            if esCambio {
                _ = await almacen.cambiarCuenta(proveedor: proveedor, token: valor)
            } else {
                _ = await almacen.vincularCuenta(proveedor: proveedor, token: valor)
            }
        }
    }

    @ViewBuilder
    private var mensaje: some View {
        if let mensaje = almacen.mensajeAccion {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(almacen.mensajeAccionEsError ? .error : .aplicado)
                    .foregroundStyle(almacen.mensajeAccionEsError ? Estilo.estadoError : Estilo.estadoActivo)
                    .accessibilityHidden(true)
                Text(mensaje)
                    .font(Estilo.cuerpo)
                    .foregroundStyle(almacen.mensajeAccionEsError ? Estilo.estadoError : Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02c.t("comun.cerrar")) {
                    almacen.mensajeAccion = nil
                    almacen.mensajeAccionEsError = false
                }
                .buttonStyle(.bridaSecundario)
            }
            .padding(Estilo.espacioGrupo)
            .background(Estilo.relleno, in: Estilo.forma(.panel))
            .overlay { Estilo.forma(.panel).strokeBorder(almacen.mensajeAccionEsError ? Estilo.estadoError : Estilo.linea, lineWidth: 1) }
            .accessibilityElement(children: .contain)
        }
    }
}

private struct ProveedorDetalle: Identifiable {
    let proveedor: Proveedor
    var id: String { proveedor.rawValue }
}

/// Contenido vivo de la hoja de detalle de una cuenta: lee el almacén en su
/// propio cuerpo para que «Comprobando…» y el resultado aparezcan con la hoja abierta.
private struct HojaDetalleCuenta: View {
    @Bindable var almacen: AlmacenApp
    let proveedor: Proveedor
    let alCambiar: () -> Void
    let alDesvincular: () -> Void

    var body: some View {
        let cuenta = almacen.cuentas.valor?.cuenta(proveedor)
        DetalleCuentaVista(
            proveedor: proveedor,
            cuenta: cuenta,
            estado: EstadoCuentaAjustes(proveedor: proveedor, cuenta: cuenta),
            marca: almacen.cuentas.marca,
            resultado: almacen.comprobacionesCuenta[proveedor],
            comprobando: almacen.comprobandoCuenta == proveedor,
            ocupada: almacen.proveedorEnVinculacion != nil || almacen.proveedorEnDesvinculacion != nil,
            alCambiar: alCambiar,
            alDesvincular: alDesvincular,
            alComprobar: {
                Task { await almacen.comprobarCuenta(proveedor: proveedor) }
            }
        )
    }
}

private struct DetalleCuentaVista: View {
    let proveedor: Proveedor
    let cuenta: CuentaVinculada?
    let estado: EstadoCuentaAjustes
    let marca: MarcaFrescura?
    let resultado: ResultadoComprobacionCuenta?
    let comprobando: Bool
    let ocupada: Bool
    let alCambiar: () -> Void
    let alDesvincular: () -> Void
    let alComprobar: () -> Void
    @Environment(\.cerrarBrida) private var dismiss

    private var vinculada: Bool { estado.vinculada }

    private var alcance: String {
        switch proveedor {
        case .hf:
            return TextosZona02c.t("cuentas.alcance-hf")
        case .civitai:
            return TextosZona02c.t("cuentas.alcance-civitai")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(proveedor.etiqueta).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                switch estado.origen {
                case .llavero:
                    InsigniaBrida(TextosZona02c.t("cuentas.insignia-llavero"), tono: .activo)
                case .archivo:
                    InsigniaBrida(TextosZona02c.t("cuentas.insignia-archivo"), tono: .aviso)
                case .sinClave:
                    Text(TextosZona02c.t("cuentas.sin-clave")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
            ReglaBrida()
            FilaClaveValor(
                TextosZona02c.t("cuentas.estado"),
                vinculada ? TextosZona02c.t("cuentas.activa") : (estado.origen == .archivo ? TextosZona02c.t("cuentas.clave-en-archivo") : TextosZona02c.t("cuentas.sin-clave")),
                anchoClave: 140
            )
            if vinculada {
                FilaClaveValor(TextosZona02c.t("cuentas.usuario"), cuenta?.usuario ?? TextosZona02c.t("comun.sin-dato"), anchoClave: 140)
                FilaClaveValor(TextosZona02c.t("cuentas.vinculada-el-etiqueta"), FormatoNumeros.fecha(texto: cuenta?.fecha), anchoClave: 140)
            }
            FilaClaveValor(TextosZona02c.t("cuentas.almacenamiento"), estado.textoAlmacenamiento, anchoClave: 140)
            if let marca {
                FilaClaveValor(TextosZona02c.t("cuentas.ultima-lectura"), marca.resumen(), anchoClave: 140)
            }
            ReglaBrida()
            Text(alcance)
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let resultado {
                Text(resultado.resumen)
                    .font(Estilo.procedencia)
                    .foregroundStyle(resultado.esError ? Estilo.estadoError : Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let aviso = estado.avisoRespaldo {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                    IconoPixel(.aviso)
                        .foregroundStyle(Estilo.estadoTrabajando)
                        .accessibilityHidden(true)
                    Text(aviso)
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if estado.puedeMostrarArchivo, let archivo = estado.archivoSecretos {
                    Button(TextosZona02c.t("cuentas.mostrar-secretos-finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: archivo)])
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(
                        TextosZona02c.t("cuentas.mostrar-secretos-finder-accesible", proveedor.etiqueta)
                    )
                }
            }
            Spacer(minLength: Estilo.espacioControl)
            HStack(spacing: Estilo.espacioControl) {
                if vinculada {
                    Button(comprobando ? TextosZona02c.t("cuentas.comprobando") : TextosZona02c.t("cuentas.comprobar-estado")) { alComprobar() }
                        .buttonStyle(.bridaSecundario)
                        .disabled(comprobando)
                }
                if vinculada {
                    Button(TextosZona02c.t("cuentas.cambiar-cuenta")) { alCambiar() }
                        .buttonStyle(.bridaPrimario)
                        .disabled(ocupada)
                    Button(TextosZona02c.t("cuentas.desvincular")) { alDesvincular() }
                        .buttonStyle(EstiloBotonBrida(tipo: .destructivo))
                        .disabled(ocupada)
                }
                Spacer(minLength: Estilo.espacioMicro)
                Button(TextosZona02c.t("comun.cerrar")) { dismiss() }
                    .buttonStyle(.bridaSecundario)
            }
        }
        .padding(Estilo.margenContenido)
        .frame(minWidth: 480, idealWidth: 540)
    }
}

extension RespuestaCuentas {
    func cuenta(_ proveedor: Proveedor) -> CuentaVinculada? {
        switch proveedor {
        case .hf: hf
        case .civitai: civitai
        }
    }
}
