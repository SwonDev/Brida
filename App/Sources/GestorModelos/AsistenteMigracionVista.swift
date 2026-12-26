//
//  AsistenteMigracionVista.swift — migración a otro Mac
//
//  Cuatro pasos: paquete, comprobaciones del Mac de destino, secciones y
//  restauración. Comprueba rutas y raíces antes de escribir, nunca crea nada
//  en el Mac de destino y recuerda revincular las cuentas: las claves no viajan.
//

import AppKit
import GestorModelosCore
import SwiftUI

@Observable
@MainActor
final class AlmacenMigracion {
    enum Paso: Int, CaseIterable {
        case paquete, comprobaciones, secciones, restaurar

        var titulo: String {
            switch self {
            case .paquete: return TextosZona02a.t("migracion.paso.paquete")
            case .comprobaciones: return TextosZona02a.t("migracion.paso.este-mac")
            case .secciones: return TextosZona02a.t("migracion.paso.secciones")
            case .restaurar: return TextosZona02a.t("migracion.paso.restaurar")
            }
        }
    }

    var paso: Paso = .paquete
    var documento: DocumentoBrida?
    var urlPaquete: URL?
    var nombre = ""
    var tamano = 0
    var comprobaciones: [ComprobacionMigracionBrida] = []
    var comprobando = false
    var seleccion = Set<SeccionRespaldoBrida>()
    var modo: ModoRestauracionBrida = .fusionar
    var restaurando = false
    var terminado = false
    var mensaje = ""
    var esError = false

    var puedeContinuar: Bool {
        switch paso {
        case .paquete: return documento != nil
        case .comprobaciones: return !ValidadorMigracionBrida.bloquea(comprobaciones)
        case .secciones: return !seleccion.isEmpty
        case .restaurar: return documento != nil && !restaurando
        }
    }

    func reiniciar() {
        paso = .paquete
        documento = nil
        urlPaquete = nil
        nombre = ""
        tamano = 0
        comprobaciones = []
        seleccion = []
        modo = .fusionar
        restaurando = false
        terminado = false
        mensaje = ""
        esError = false
    }

    func cargar(_ url: URL) {
        switch ExportadorBrida.leerSeguro(de: url) {
        case .success(let datos):
            switch ExportadorBrida.importar(datos) {
            case .success(let leido):
                documento = leido
                urlPaquete = url
                nombre = url.lastPathComponent
                tamano = datos.count
                seleccion = seccionesIncluidas(en: leido)
                mensaje = ""
                esError = false
                paso = .comprobaciones
            case .failure(let error):
                esError = true
                mensaje = TextosZona02a.t("migracion.error.sin-importar", error.motivo)
            }
        case .failure(let error):
            esError = true
            mensaje = TextosZona02a.t("migracion.error.sin-importar", error.motivo)
        }
    }

    func comprobar(almacen: AlmacenApp) async {
        comprobando = true
        defer { comprobando = false }
        if almacen.almacenamiento.valor == nil {
            await almacen.cargarAlmacenamiento()
        }
        let raizModelos = (almacen.almacenamiento.valor?.raiz ?? almacen.almacenamiento.valor?.volumen?.ruta)
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let raizDatos = AlmacenBrida.base()
        comprobaciones = ValidadorMigracionBrida.comprobar(
            raizDatos: raizDatos,
            raizModelos: raizModelos,
            paquete: urlPaquete,
            tamanoPaquete: tamano,
            espacioLibre: ValidadorMigracionBrida.espacioLibre(en: raizDatos.deletingLastPathComponent())
        )
    }

    func seccionesIncluidas(en documento: DocumentoBrida) -> Set<SeccionRespaldoBrida> {
        if let paquete = documento.paquete {
            return Set(paquete.incluidas)
        }
        var incluidas: Set<SeccionRespaldoBrida> = [.ajustes, .manifiesto]
        if documento.favoritos != nil { incluidas.insert(.favoritos) }
        if documento.conversaciones != nil { incluidas.insert(.conversaciones) }
        if documento.coleccionesX != nil { incluidas.insert(.coleccionesX) }
        if documento.perfilesInferencia != nil { incluidas.insert(.perfilesInferencia) }
        if documento.recetasModelos != nil { incluidas.insert(.recetasModelos) }
        if documento.cuentasReferencia != nil { incluidas.insert(.cuentasReferencia) }
        if documento.memoriaAsistente != nil { incluidas.insert(.memoriaAsistente) }
        if documento.personasAsistente != nil { incluidas.insert(.personasAsistente) }
        return incluidas
    }

    /// Elementos y bytes por sección: del paquete si los declara; si no, medidos.
    func medida(de seccion: SeccionRespaldoBrida) -> (elementos: Int, bytes: Int) {
        guard let documento else { return (0, 0) }
        if let paquete = documento.paquete,
           let fila = paquete.secciones.first(where: { $0.seccion == seccion }) {
            return (fila.elementos, fila.bytes)
        }
        do {
            let datos = try ExportadorBrida.datosPorSeccion(de: documento)
            return (datos[seccion]?.elementos ?? 0, datos[seccion]?.datos.count ?? 0)
        } catch {
            // Sin medida no se inventan ceros: cero elementos y cero bytes y el fallo registrado.
            RegistroCopiaBrida.falloDeMedida(error)
            return (0, 0)
        }
    }
}

nonisolated private enum ColumnaMigracion: Hashable, Sendable {
    case incluir, seccion, elementos, bytes
}

private struct FilaMigracion: Identifiable, Sendable {
    let seccion: SeccionRespaldoBrida
    let elementos: Int
    let bytes: Int
    var id: SeccionRespaldoBrida { seccion }
}

struct AsistenteMigracionVista: View {
    let importacion: AlmacenImportacion
    let alTerminar: () -> Void
#if !BRIDA_SIN_CAPTURAS
    /// Paquete y paso para las capturas; en uso normal llegan vacíos.
    var paqueteCaptura: URL? = nil
    var pasoCaptura: AlmacenMigracion.Paso? = nil
#endif

    @Environment(AlmacenApp.self) private var almacen
    @Environment(PreferenciasApp.self) private var preferencias
    @Environment(AlmacenFavoritos.self) private var favoritos
    @State private var estado = AlmacenMigracion()
#if !BRIDA_SIN_CAPTURAS
    @State private var semillaCapturaAplicada = false
#endif

    private static var columnas: [ColumnaTabla<ColumnaMigracion>] {
        [
            ColumnaTabla(.incluir, "", ancho: .fijo(34)),
            ColumnaTabla(.seccion, TextosZona02a.t("migracion.columna.seccion"), ancho: .flexible(minimo: 230)),
            ColumnaTabla(.elementos, TextosZona02a.t("migracion.columna.elementos"), ancho: .fijo(88), alineacion: .fin),
            ColumnaTabla(.bytes, TextosZona02a.t("migracion.columna.tamano"), ancho: .fijo(92), alineacion: .fin),
        ]
    }

    var body: some View {
        PanelBrida(
            titulo: TextosZona02a.t("migracion.titulo"),
            detalle: TextosZona02a.t("migracion.detalle")
        ) {
            pasos
            ReglaBrida()
            contenido
            if !estado.mensaje.isEmpty {
                Text(estado.mensaje)
                    .font(Estilo.ayuda)
                    .foregroundStyle(estado.esError ? Estilo.estadoError : Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ReglaBrida()
            pie
        }
        .frame(minWidth: 800)
        .task {
            await importacion.actualizarEstadoLocal(
                almacen: almacen, favoritos: favoritos, preferencias: preferencias
            )
#if !BRIDA_SIN_CAPTURAS
            await aplicarSemillaDeCaptura()
#endif
        }
    }

#if !BRIDA_SIN_CAPTURAS
    /// Abre el asistente en el paso pedido con un paquete real, solo en capturas.
    private func aplicarSemillaDeCaptura() async {
        guard !semillaCapturaAplicada, let paqueteCaptura else { return }
        semillaCapturaAplicada = true
        estado.cargar(paqueteCaptura)
        guard let pasoCaptura else { return }
        estado.paso = pasoCaptura
        if pasoCaptura == .comprobaciones {
            await estado.comprobar(almacen: almacen)
        }
    }
#endif

    // MARK: - Pasos

    private var pasos: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            ForEach(Array(AlmacenMigracion.Paso.allCases.enumerated()), id: \.element.rawValue) { indice, paso in
                HStack(spacing: Estilo.espacioMicro) {
                    Text(String(format: "%02d", indice + 1))
                        .font(Estilo.mono(11))
                        .foregroundStyle(paso == estado.paso ? Estilo.acento : Estilo.textoSecundario)
                    Text(paso.titulo)
                        .font(Estilo.mono(12))
                        .foregroundStyle(paso == estado.paso ? Estilo.textoEnfasis : Estilo.textoSecundario)
                }
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(paso == estado.paso ? Estilo.acento : Color.clear)
                        .frame(height: 1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TextosZona02a.t("migracion.paso.accesible", String(indice + 1), paso.titulo))
                .accessibilityValue(paso == estado.paso ? TextosZona02a.t("migracion.paso.actual") : "")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Contenido por paso

    @ViewBuilder
    private var contenido: some View {
        switch estado.paso {
        case .paquete:
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if estado.documento == nil {
                    Text(TextosZona02a.t("migracion.paquete.elegir"))
                        .font(Estilo.cuerpo)
                        .foregroundStyle(Estilo.textoCuerpo)
                } else {
                    filaDato(TextosZona02a.t("migracion.dato.paquete"), estado.nombre)
                    filaDato(TextosZona02a.t("migracion.dato.tamano"), FormatoNumeros.bytes(estado.tamano))
                    filaDato(TextosZona02a.t("migracion.dato.contenido"), TextosZona02a.t("migracion.contenido.resumen", String(estado.seleccion.count), estado.documento?.paquete == nil ? TextosZona02a.t("migracion.contenido.completa") : TextosZona02a.t("migracion.contenido.selectiva")))
                }
                Button(TextosZona02a.t("migracion.paquete.boton")) { elegirPaquete() }
                    .buttonStyle(EstiloBotonBrida(tipo: estado.documento == nil ? .primario : .secundario))
                    .accessibilityLabel(TextosZona02a.t("migracion.paquete.accesible"))
            }

        case .comprobaciones:
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if estado.comprobando {
                    EstadoCargando(seccion: TextosZona02a.t("migracion.cargando.rutas"), forma: .lineas)
                } else {
                    ForEach(estado.comprobaciones) { comprobacion in
                        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                            IconoPixel(icono(comprobacion.estado))
                                .foregroundStyle(color(comprobacion.estado))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(comprobacion.titulo)
                                    .font(Estilo.mono(12))
                                    .foregroundStyle(Estilo.textoEnfasis)
                                Text(comprobacion.detalle)
                                    .font(Estilo.ayuda)
                                    .foregroundStyle(Estilo.textoSecundario)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Text(texto(comprobacion.estado))
                                .font(Estilo.ayuda)
                                .foregroundStyle(color(comprobacion.estado))
                        }
                        .padding(.vertical, Estilo.espacioMicro)
                    }
                }
                Button(TextosZona02a.t("migracion.comprobar.boton")) {
                    Task { await estado.comprobar(almacen: almacen) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(estado.comprobando)
                .accessibilityLabel(TextosZona02a.t("migracion.comprobar.accesible"))
            }

        case .secciones:
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                TablaBrida(
                    tabla: "migracion-secciones",
                    columnas: Self.columnas,
                    datos: filas
                ) { fila in
                    FilaTablaBrida(tabla: "migracion-secciones", columnas: Self.columnas) { col in
                        switch col.clave {
                        case .incluir:
                            CasillaSeccionBrida(
                                activa: estado.seleccion.contains(fila.seccion),
                                etiqueta: fila.seccion.titulo,
                                habilitada: fila.elementos > 0 || fila.seccion == .ajustes
                            ) {
                                alternar(fila.seccion)
                            }
                        case .seccion:
                            Text(fila.seccion.titulo)
                                .font(Estilo.cuerpo)
                                .foregroundStyle(Estilo.textoEnfasis)
                                .lineLimit(1)
                        case .elementos:
                            Text(FormatoNumeros.entero(fila.elementos))
                                .font(Estilo.mono(12))
                                .monospacedDigit()
                                .foregroundStyle(Estilo.textoEnfasis)
                        case .bytes:
                            Text(fila.bytes > 0 ? FormatoNumeros.bytes(fila.bytes) : "—")
                                .font(Estilo.mono(12))
                                .monospacedDigit()
                                .foregroundStyle(Estilo.textoSecundario)
                        }
                    }
                }
                HStack(spacing: Estilo.espacioControl) {
                    Text(TextosZona02a.t("migracion.seleccion.resumen", String(estado.seleccion.count), FormatoNumeros.bytes(bytesSeleccionados)))
                        .font(Estilo.mono(12))
                        .monospacedDigit()
                        .foregroundStyle(Estilo.textoSecundario)
                    Spacer(minLength: 0)
                }
                Text(TextosZona02b.texto("zona02b.copias.queda-fuera"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .restaurar:
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if estado.terminado {
                    HStack(spacing: Estilo.espacioControl) {
                        IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo)
                        Text(TextosZona02a.t("migracion.restaurado.titulo"))
                            .font(Estilo.encabezado)
                            .foregroundStyle(Estilo.textoEnfasis)
                    }
                    if !importacion.cuentasARevincular.isEmpty {
                        Text(TextosZona02a.t("migracion.cuentas.revincular", nombres(importacion.cuentasARevincular)))
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.estadoTrabajando)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !importacion.planesPendientes.isEmpty {
                        Text(TextosZona02a.t("migracion.planes.pendientes", String(importacion.planesPendientes.count)))
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                    }
                } else {
                    HStack(spacing: Estilo.espacioGrupo) {
                        EtiquetaBrida(TextosZona02a.t("migracion.modo.etiqueta"))
                        SelectorBrida(
                            opciones: [(ModoRestauracionBrida.fusionar, TextosZona02a.t("migracion.modo.fusionar")), (.sustituir, TextosZona02a.t("migracion.modo.sustituir"))],
                            seleccion: Binding(
                                get: { estado.modo },
                                set: { estado.modo = $0 }
                            ),
                            etiquetaAccesible: TextosZona02a.t("migracion.modo.accesible")
                        )
                        Spacer(minLength: 0)
                    }
                    Text(estado.modo == .fusionar
                         ? TextosZona02a.t("migracion.modo.fusionar.ayuda")
                         : TextosZona02a.t("migracion.modo.sustituir.ayuda"))
                        .font(Estilo.ayuda)
                        .foregroundStyle(Estilo.textoSecundario)
                    filaDato(TextosZona02a.t("migracion.dato.secciones"), TextosZona02a.t("migracion.secciones.cuenta", String(estado.seleccion.count), String(SeccionRespaldoBrida.allCases.count)))
                    filaDato(TextosZona02a.t("migracion.dato.copia-previa"), TextosZona02a.t("migracion.copia-previa.detalle"))
                }
            }
        }
    }

    private var filas: [FilaMigracion] {
        SeccionRespaldoBrida.allCases.map { seccion in
            let medida = estado.medida(de: seccion)
            return FilaMigracion(seccion: seccion, elementos: medida.elementos, bytes: medida.bytes)
        }
    }

    private var bytesSeleccionados: Int {
        estado.seleccion.reduce(0) { total, seccion in
            total + estado.medida(de: seccion).bytes
        }
    }

    // MARK: - Pie

    private var pie: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button(estado.terminado ? TextosZona02a.t("comun.cerrar") : TextosZona02a.t("comun.cancelar")) { alTerminar() }
                .buttonStyle(.bridaSecundario)
            Spacer(minLength: 0)
            if estado.paso != .paquete && !estado.terminado {
                Button(TextosZona02a.t("comun.atras")) { atras() }
                    .buttonStyle(.bridaSecundario)
            }
            if estado.terminado {
                Button(TextosZona02a.t("comun.cerrar")) { alTerminar() }
                    .buttonStyle(.bridaPrimario)
                    .keyboardShortcut(.defaultAction)
            } else if estado.paso == .restaurar {
                Button(estado.restaurando ? TextosZona02a.t("migracion.restaurando") : TextosZona02a.t("migracion.restaurar.secciones", String(estado.seleccion.count))) {
                    restaurar()
                }
                .buttonStyle(.bridaPrimario)
                .disabled(!estado.puedeContinuar)
                .retornoConfirma(salvoSi: estado.modo == .sustituir)
            } else {
                Button(TextosZona02a.t("comun.continuar")) { continuar() }
                    .buttonStyle(.bridaPrimario)
                    .disabled(!estado.puedeContinuar)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func continuar() {
        guard estado.puedeContinuar else { return }
        switch estado.paso {
        case .paquete:
            estado.paso = .comprobaciones
            Task { await estado.comprobar(almacen: almacen) }
        case .comprobaciones:
            estado.paso = .secciones
        case .secciones:
            estado.paso = .restaurar
        case .restaurar:
            restaurar()
        }
    }

    private func atras() {
        guard let anterior = AlmacenMigracion.Paso(rawValue: estado.paso.rawValue - 1) else { return }
        estado.paso = anterior
    }

    private func alternar(_ seccion: SeccionRespaldoBrida) {
        if estado.seleccion.contains(seccion) {
            estado.seleccion.remove(seccion)
        } else {
            estado.seleccion.insert(seccion)
        }
    }

    private func elegirPaquete() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.prompt = TextosZona02a.t("zona02a.asistentemigracionvistaswift.002")
        panel.message = TextosZona02a.t("zona02a.asistentemigracionvistaswift.003")
        panel.begin { respuesta in
            guard respuesta == .OK, let url = panel.url else { return }
            Task { @MainActor in estado.cargar(url) }
        }
    }

    private func restaurar() {
        guard let documento = estado.documento, !estado.seleccion.isEmpty else { return }
        Task {
            estado.restaurando = true
            defer { estado.restaurando = false }
            do {
                try await importacion.confirmar(
                    documento,
                    modo: estado.modo,
                    preferencias: preferencias,
                    restauracion: RestauracionBrida.compartida,
                    favoritos: favoritos,
                    almacen: almacen,
                    seleccion: estado.seleccion
                )
                estado.terminado = true
                estado.mensaje = ""
                estado.esError = false
                await importacion.actualizarEstadoLocal(
                    almacen: almacen, favoritos: favoritos, preferencias: preferencias
                )
            } catch {
                estado.esError = true
                estado.mensaje = TextosZona02a.t("migracion.error.no-aplicada", ErrorLegible.causa(error))
            }
        }
    }

    // MARK: - Piezas

    private func filaDato(_ titulo: String, _ valor: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            EtiquetaBrida(titulo).frame(width: Estilo.escalado(120), alignment: .leading)
            Text(valor)
                .font(Estilo.mono(12))
                .foregroundStyle(Estilo.textoEnfasis)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func icono(_ estado: ComprobacionMigracionBrida.Estado) -> IconoBrida {
        switch estado {
        case .correcto: return .aplicado
        case .aviso: return .aviso
        case .error: return .error
        }
    }

    private func color(_ estado: ComprobacionMigracionBrida.Estado) -> Color {
        switch estado {
        case .correcto: return Estilo.estadoActivo
        case .aviso: return Estilo.estadoTrabajando
        case .error: return Estilo.estadoError
        }
    }

    private func texto(_ estado: ComprobacionMigracionBrida.Estado) -> String {
        switch estado {
        case .correcto: return TextosZona02a.t("zona02a.asistentemigracionvistaswift.001")
        case .aviso: return TextosZona02a.t("zona02a.asistentemigracionvistaswift.005")
        case .error: return TextosZona02a.t("zona02a.asistentemigracionvistaswift.006")
        }
    }

    private func nombres(_ cuentas: [CuentaReferenciaRespaldo]) -> String {
        cuentas.map { cuenta in
            guard let usuario = cuenta.usuario, !usuario.isEmpty else { return cuenta.etiqueta }
            return TextosZona02a.t("zona02a.asistentemigracionvistaswift.004", String(describing: (cuenta.etiqueta)), String(describing: (usuario)))
        }.joined(separator: ", ")
    }
}
