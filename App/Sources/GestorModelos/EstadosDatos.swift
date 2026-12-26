//
//  EstadosDatos.swift — estados comunes de las vistas con datos
//
//  Cargando, vacío, error y obsoleto son explícitos y accesibles:
//  - cargando: esqueleto con la geometría final (`EsqueletosBrida.swift`);
//  - vacío: icono pixel de la sección y una acción;
//  - error: causa, acción y «Copiar diagnóstico» con rutas y tokens redactados;
//  - obsoleto: conserva los datos a la vista mientras propone refrescarlos.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Franja de aviso para datos con más de 15 minutos sin refrescar. Atenuación de los datos
/// obsoletos, la misma en matriz y vistas: legible en claro y oscuro.
enum AtenuacionObsoleta {
    /// Medida: a 0,95 el peor par de texto llega a 4,64:1 en claro y oscuro (WCAG AA ≥ 4,5:1).
    /// Por debajo de ~0,9 el texto secundario incumple; la señal de obsoleto va en el banner.
    static let opacidad: Double = 0.95
    /// Desaturación suave: marca el dato obsoleto sin tocar el contraste del texto gris.
    static let saturacion: Double = 0.4
}

extension EnvironmentValues {
    /// Altura visible del área de contenido de la sección: el estado vacío se centra en ella.
    @Entry var alturaAreaContenido: CGFloat = 0
}

struct AvisoObsoleto: View {
    let marca: MarcaFrescura
    /// Sin acción real (p. ej. el estado forzado de captura), el banner no muestra «Actualizar».
    let refrescar: (() -> Void)?
    @Environment(\.falloDeLecturaDicho) private var falloDicho

    var body: some View {
        if !falloDicho { aviso }
    }

    private var aviso: some View {
        HStack(spacing: Estilo.separacion) {
            IconoPixel(.desactualizado)
                .foregroundStyle(Estilo.estadoTrabajando)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ContratoUX.datosDesactualizados)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                // Una ayuda, sin repetir el botón que ya está al lado.
                AyudaUnaLineaBrida(marca.frasePendiente())
            }
            Spacer(minLength: 0)
            if let refrescar {
                Button(ContratoUX.actualizar, action: refrescar).buttonStyle(.bridaSecundario)
            }
        }
        .modifier(MarcoAviso())
        .accessibilityElement(children: .contain)
    }
}

/// Un aviso suelto lleva su caja. Dentro de otra sería un marco en otro marco: queda en una línea con su regla.
private struct MarcoAviso: ViewModifier {
    @Environment(\.dentroDeCaja) private var dentro

    func body(content: Content) -> some View {
        if dentro {
            VStack(spacing: Estilo.espacioControl) {
                content
                ReglaBrida()
            }
        } else {
            content.margenCaja(Estilo.espacioTarjeta).cajaBrida()
        }
    }
}

/// Estado de carga: esqueleto con la forma del contenido, nunca un girador. La carga principal de una
/// sección pasa su `forma`; una secundaria (hoja, inspector, panel) usa líneas.
struct EstadoCargando: View {
    let seccion: String
    var forma: FormaEsqueleto
    /// Columnas de la tabla real para el ancho medido; solo las usa `forma: .tablaColumnas`.
    var columnas: ((CGFloat) -> [ColumnaTabla<String>])?

    init(seccion: String, forma: FormaEsqueleto = .lineas,
         columnas: ((CGFloat) -> [ColumnaTabla<String>])? = nil) {
        self.seccion = seccion
        self.forma = forma
        self.columnas = columnas
    }

    var body: some View {
        EsqueletoBrida(
            forma: forma,
            seccion: seccion,
            columnas: columnas
        )
        .onAppear { SondaFluidez.esqueleto(true, seccion) }
        .onDisappear { SondaFluidez.esqueleto(false) }
    }
}

/// Acción primaria de recuperación. El rótulo y el comportamiento viajan
/// juntos para evitar botones aparentes que no hagan nada.
struct AccionEstadoBrida {
    let titulo: String
    let ejecutar: () -> Void

    init(_ titulo: String, ejecutar: @escaping () -> Void) {
        self.titulo = ContratoUX.normalizar(titulo)
        self.ejecutar = ejecutar
    }
}

/// Contrato común de un vacío: qué falta, qué puede hacer la persona y dónde
/// ampliar contexto. El catálogo de estados puede proyectarse aquí sin duplicar
/// textos.
struct ContratoVacioBrida {
    let titulo: String
    let ayuda: String
    let icono: IconoBrida
    let accion: AccionEstadoBrida
    let detalleProgresivo: String?

    init(
        titulo: String,
        ayuda: String,
        icono: IconoBrida,
        accion: AccionEstadoBrida,
        detalleProgresivo: String? = nil
    ) {
        self.titulo = ContratoUX.normalizar(titulo)
        self.ayuda = ContratoUX.normalizar(ayuda)
        self.icono = icono
        self.accion = accion
        let detalleLimpio = detalleProgresivo.map(ContratoUX.normalizar)
        self.detalleProgresivo = detalleLimpio?.isEmpty == true ? nil : detalleLimpio
    }
}

/// Pista para abrir desde un error. Sin pista, la hoja diagnostica todo el
/// catálogo; con código o instancia, filtra lo que la persona está viendo.
struct ArregloAsistenteBrida: Equatable, Sendable {
    let codigo: String?
    let instancia: String?

    init(codigo: String? = nil, instancia: String? = nil) {
        self.codigo = codigo
        self.instancia = instancia
    }
}

/// Estado vacío o de error con causa y salida operable.
/// - Vacío: icono de la sección y una acción con rótulo propio.
/// - Error: causa, siguiente paso y «Copiar diagnóstico» (datos sensibles redactados).
///
/// Dos composiciones, y las elige el sitio, no quien lo pide. Un error que ocupa el sitio de la sección va centrado en
/// él; dentro de una caja, o en una hoja, va en línea y arriba a la izquierda. Un vacío se centra con `.centrado()`.
struct EstadoSinDatos: View {
    let titulo: String
    let causa: String
    let esError: Bool
    /// Rótulo de la acción; por defecto «Reintentar lectura» o «Volver a leer».
    let accion: String?
    /// Texto técnico para el diagnóstico (p. ej. `EstadoSeccionDatos.detalle`).
    let detalle: String?
    /// Copy adicional y seguro para la persona; no se mezcla con el diagnóstico.
    let detalleProgresivo: String?
    /// Si una condición global afecta a la acción, queda deshabilitada con su motivo.
    let bloqueo: AccionAfectable?
    /// Sin acción (p. ej. el botón que reintenta ya está al lado): solo «Copiar diagnóstico».
    let refrescar: (() -> Void)?
    /// Ilustración propia de una pestaña; si falta se usa la de la sección activa.
    var icono: IconoBrida?
    /// Centra el bloque en el área disponible, con ancho máximo legible. Sin decirlo, lo decide `vaCentrado`.
    private(set) var centrar: Bool?
    /// Todo error ofrece «Arreglar con el Asistente». La pista solo filtra.
    private(set) var arreglo = ArregloAsistenteBrida()
    private(set) var permiteArreglo = true
    @Environment(\.alturaAreaContenido) private var alturaArea
    @Environment(\.dentroDeCaja) private var dentroDeCaja

    @Environment(EstadoSecciones.self) private var secciones: EstadoSecciones?
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?
    @State private var copiado = false
    private var ayudaUnaLinea = false

    init(
        titulo: String, causa: String, esError: Bool,
        accion: String? = nil, detalle: String? = nil, detalleProgresivo: String? = nil,
        bloqueo: AccionAfectable? = nil,
        refrescar: (() -> Void)? = nil, icono: IconoBrida? = nil
    ) {
        self.titulo = titulo
        self.causa = causa
        self.esError = esError
        self.accion = accion
        self.detalle = detalle
        self.detalleProgresivo = detalleProgresivo
        self.bloqueo = bloqueo
        self.refrescar = refrescar
        self.icono = icono
    }

    /// Renderiza un vacío con recuperación explícita y una ayuda breve.
    init(vacio contrato: ContratoVacioBrida, bloqueo: AccionAfectable? = nil) {
        self.init(
            titulo: contrato.titulo,
            causa: contrato.ayuda,
            esError: false,
            accion: contrato.accion.titulo,
            detalleProgresivo: contrato.detalleProgresivo,
            bloqueo: bloqueo,
            refrescar: contrato.accion.ejecutar,
            icono: contrato.icono
        )
        ayudaUnaLinea = true
    }

    /// Error tipado: la causa visible sale de `ErrorLegible` y el texto
    /// técnico completo solo viaja en «Copiar diagnóstico».
    init(
        titulo: String, error: Error, accion: String? = nil, bloqueo: AccionAfectable? = nil,
        refrescar: (() -> Void)? = nil
    ) {
        let presentacion = ErrorLegible.presentar(error)
        self.init(titulo: titulo, causa: presentacion.causa, esError: true, accion: accion,
                  detalle: presentacion.detalle, bloqueo: bloqueo, refrescar: refrescar)
    }

    /// Error con copy visible, recuperación obligatoria y acción vinculada.
    init(titulo: String, causa: String, accion: AccionEstadoBrida,
         detalle: String? = nil, detalleProgresivo: String? = nil,
         bloqueo: AccionAfectable? = nil) {
        self.init(titulo: titulo, causa: causa, esError: true, accion: accion.titulo,
                  detalle: detalle, detalleProgresivo: detalleProgresivo,
                  bloqueo: bloqueo, refrescar: accion.ejecutar)
    }

    /// Pista del fallo que hay detrás de este error.
    func conArreglo(codigo: String? = nil, instancia: String? = nil) -> EstadoSinDatos {
        var copia = self
        copia.arreglo = ArregloAsistenteBrida(codigo: codigo, instancia: instancia)
        copia.permiteArreglo = true
        return copia
    }

    /// Un error interno de la propia hoja no vuelve a ofrecer la hoja.
    func sinArreglo() -> EstadoSinDatos {
        var copia = self
        copia.permiteArreglo = false
        return copia
    }

    /// Versión centrada del bloque de vacío o error.
    func centrado() -> EstadoSinDatos {
        var copia = self
        copia.centrar = true
        return copia
    }

    /// En línea aunque ocupe la sección: lo que hay al lado o debajo tiene que seguir a la vista.
    func enLinea() -> EstadoSinDatos {
        var copia = self
        copia.centrar = false
        return copia
    }

    /// Si va centrado. Función pura (pruebas).
    static func vaCentrado(pedido: Bool?, esError: Bool, dentroDeCaja: Bool, alturaArea: CGFloat) -> Bool {
        pedido ?? (esError && !dentroDeCaja && alturaArea > 0)
    }

    /// Icono propio del vacío, sin cambiar el resto del bloque.
    func conIcono(_ icono: IconoBrida) -> EstadoSinDatos {
        var copia = self
        copia.icono = icono
        return copia
    }

    private var rotuloAccion: String {
        accion ?? (esError ? ContratoUX.reintentarLectura : ContratoUX.volverALeer)
    }

    /// Nunca se pinta un volcado técnico: si `causa` lo es, se muestra una
    /// causa clara y el original pasa al diagnóstico junto a `detalle`.
    private var presentacion: ErrorLegible.Presentacion { ErrorLegible.presentar(texto: causa) }

    /// Detalle a la vista bajo «Más detalles»: el copy seguro del contrato o,
    /// si falta, el técnico ya redactado. Nunca repite la causa visible.
    private var detalleVisible: String? {
        if let detalleProgresivo { return detalleProgresivo }
        guard let detalle else { return nil }
        let redactado = DiagnosticoBrida.redactar(detalle)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !redactado.isEmpty,
              redactado.localizedCaseInsensitiveCompare(presentacion.causa) != .orderedSame
        else { return nil }
        return redactado
    }

    private var detalleDiagnostico: String? { Self.detalleDiagnostico(causa: causa, detalle: detalle) }

    /// Detalle técnico que copia «Copiar diagnóstico»: el `detalle` recibido y,
    /// si la causa era un volcado, ese volcado; sin repetir. Función pura (tests).
    static func detalleDiagnostico(causa: String, detalle: String?) -> String? {
        let partes = [detalle, ErrorLegible.presentar(texto: causa).detalle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var vistos: Set<String> = []
        let unicas = partes.filter { vistos.insert($0).inserted }
        return unicas.isEmpty ? nil : unicas.joined(separator: "\n")
    }

    var body: some View {
        if Self.vaCentrado(pedido: centrar, esError: esError, dentroDeCaja: dentroDeCaja, alturaArea: alturaArea) {
            bloqueCentrado
                .padding(.vertical, Estilo.espacioSeccion)
                // El aire que la sección deja por encima y por debajo ya cuenta: así no asoma una barra que no lleva a nada.
                .frame(maxWidth: .infinity, minHeight: max(0, alturaArea - Estilo.espacioTarjeta - Estilo.espacioSeccion))
        } else {
            bloqueEnLinea
        }
    }

    /// Lo único que hay que mirar: qué pasa, por qué y qué hacer, en el centro del sitio que ocuparían los datos.
    private var bloqueCentrado: some View {
        VStack(spacing: Estilo.espacioTarjeta) {
            if esError {
                IconoVacioSeccion(seccion: nil, icono: .error, color: Estilo.estadoError)
            } else {
                IconoVacioSeccion(seccion: secciones?.seccion.id, icono: icono)
            }
            VStack(spacing: Estilo.espacioControl) {
                Text(titulo)
                    .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Text(presentacion.causa)
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: ContratoUX.anchoLectura)
            filaDeBotones(.center)
            if let detalleVisible {
                DivulgacionProgresivaBrida(detalleVisible, centrada: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: ContratoUX.anchoLectura)
            }
        }
        .sinDibujoDetras()
        .accessibilityElement(children: .contain)
    }

    private var bloqueEnLinea: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(spacing: Estilo.espacioControl) {
                if esError {
                    IconoPixel(.error)
                        .foregroundStyle(Estilo.estadoError)
                        .accessibilityHidden(true)
                } else {
                    IconoVacioSeccion(seccion: secciones?.seccion.id, icono: icono)
                }
                Text(titulo)
                    .font(Estilo.encabezado)
                    .foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if ayudaUnaLinea {
                AyudaUnaLineaBrida(presentacion.causa)
                    .frame(maxWidth: ContratoUX.anchoLectura, alignment: .leading)
            } else {
                Text(presentacion.causa)
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .frame(maxWidth: ContratoUX.anchoLectura, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            filaDeBotones(.leading)
                .padding(.top, Estilo.espacioMicro)
            // Lo técnico empieza plegado; la causa y la acción quedan a la vista.
            if let detalleVisible {
                DivulgacionProgresivaBrida(detalleVisible)
                    .frame(maxWidth: ContratoUX.anchoLectura, alignment: .leading)
                    .padding(.top, Estilo.espacioMicro)
            }
        }
        .sinDibujoDetras()
        // Dentro de una caja el aire ya lo pone ella.
        .padding(.vertical, dentroDeCaja ? Estilo.espacioControl : Estilo.espacioSeccion)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }

    /// Los rótulos se leen siempre enteros: en fila; si no caben, en fila con «Reintentar» corto; y, como último
    /// recurso, uno bajo otro.
    private func filaDeBotones(_ alineacion: HorizontalAlignment) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Estilo.espacioControl) { botones(corto: false) }
            HStack(spacing: Estilo.espacioControl) { botones(corto: true) }
            VStack(alignment: alineacion, spacing: Estilo.espacioControl) { botones(corto: true) }
        }
    }

    /// Rótulo corto y claro para huecos estrechos; los rótulos propios no cambian.
    private var rotuloCorto: String {
        accion ?? (esError ? ContratoUX.reintentar : ContratoUX.volverALeer)
    }

    @ViewBuilder
    private func botones(corto: Bool) -> some View {
        if esError, permiteArreglo, let almacen {
            Button {
                almacen.abrirReparacion(codigo: arreglo.codigo, instancia: arreglo.instancia)
            } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.asistente)
                    Text(TextosZona02a.t("estado.arreglar-asistente"))
                }
            }
            .buttonStyle(.bridaPrimario)
            .tooltipBrida(TextosZona02a.t("estado.arreglar-asistente.ayuda"))
            .accessibilityLabel(TextosZona02a.t("estado.arreglar-asistente"))
            .fixedSize()
        }
        if let refrescar { botonAccion(refrescar, corto: corto).fixedSize() }
        if esError { botonDiagnostico.fixedSize() }
    }

    @ViewBuilder
    private func botonAccion(_ accion: @escaping () -> Void, corto: Bool) -> some View {
        // Un vacío con salida propia la lleva en primario; volver a leer es lo de siempre.
        let boton = Button(corto ? rotuloCorto : rotuloAccion, action: accion)
            .buttonStyle(!esError && self.accion != nil ? .bridaPrimario : .bridaSecundario)
            .accessibilityLabel(rotuloAccion)
        if let bloqueo { boton.deshabilitadaPorCondicion(bloqueo) } else { boton }
    }

    private var botonDiagnostico: some View {
        Button {
            copiarDiagnostico()
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.copiar)
                Text(copiado ? ContratoUX.diagnosticoCopiado : ContratoUX.copiarDiagnostico)
            }
        }
        .buttonStyle(.bridaSecundario)
        .tooltipBrida(TextosZona02a.t("zona02a.estadosdatosswift.001"))
        .accessibilityLabel(copiado ? ContratoUX.diagnosticoCopiado : ContratoUX.copiarDiagnostico)
    }

    private func copiarDiagnostico() {
        let texto = DiagnosticoBrida.texto(
            titulo: titulo, causa: presentacion.causa, detalle: detalleDiagnostico,
            seccion: secciones?.seccion.titulo,
            condicion: almacen?.estadoCondiciones.banda,
            internos: LectorArchivosLocalesSistema().erroresInternos()
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(texto, forType: .string)
        copiado = true
        AccessibilityNotification.Announcement(TextosZona02a.t("zona02a.estadosdatosswift.002")).post()
        Task {
            try? await Task.sleep(for: .seconds(2))
            copiado = false
        }
    }
}

/// Icono pixel de la sección en un recuadro: la «ilustración» del estado vacío.
struct IconoVacioSeccion: View {
    let seccion: String?
    var icono: IconoBrida? = nil
    var color: Color? = nil

    var body: some View {
        IconoPixel(icono ?? seccion.map(IconoBrida.seccion) ?? .vacio, tamano: .grande)
            .foregroundStyle(color ?? Estilo.acento)
            .frame(width: 44, height: 44)
            .background(Estilo.superficieSecundaria, in: Estilo.forma(.panel))
            .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

// MARK: - Diagnóstico

/// Texto copiable de un error. Siempre redactado: nada sale con rutas del
/// usuario ni claves. Puro y sin portapapeles, para poder probarlo.
enum DiagnosticoBrida {
    static func texto(
        titulo: String, causa: String, detalle: String?, seccion: String?,
        condicion: CondicionGlobal?, internos: [ErrorInternoServicio] = [], fecha: Date = Date(),
        usuario: String = NSUserName(), carpetaPersonal: String = NSHomeDirectory()
    ) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? TextosZona02a.t("zona02a.estadosdatosswift.003")
        var lineas = [
            TextosZona02a.t("zona02a.estadosdatosswift.004"),
            TextosZona02a.t("zona02a.estadosdatosswift.005", String(describing: (version))),
            TextosZona02a.t("zona02a.estadosdatosswift.011", String(describing: (ProcessInfo.processInfo.operatingSystemVersionString))),
            TextosZona02a.t("zona02a.estadosdatosswift.006", String(describing: (fecha.formatted(.iso8601)))),
        ]
        if let seccion { lineas.append(TextosZona02a.t("zona02a.estadosdatosswift.007", String(describing: (seccion)))) }
        lineas.append(TextosZona02a.t("zona02a.estadosdatosswift.012", String(describing: (titulo))))
        lineas.append(TextosZona02a.t("zona02a.estadosdatosswift.013", String(describing: (causa))))
        if let condicion { lineas.append(TextosZona02a.t("zona02a.estadosdatosswift.008", String(describing: (condicion.titulo)))) }
        if let detalle, !detalle.isEmpty { lineas.append(TextosZona02a.t("zona02a.estadosdatosswift.009", String(describing: (detalle)))) }
        // El servicio solo contesta «error interno»; dónde fue está en su registro, y es lo que hace falta para arreglarlo.
        if !internos.isEmpty {
            lineas.append(TextosZona02a.t("zona02a.estadosdatosswift.016"))
            lineas += internos.map { "- " + $0.resumen }
        }
        return redactar(lineas.joined(separator: "\n"), usuario: usuario, carpetaPersonal: carpetaPersonal)
    }

    static func redactar(
        _ entrada: String, usuario: String = NSUserName(), carpetaPersonal: String = NSHomeDirectory()
    ) -> String {
        RedaccionDiagnostico.redactar(entrada, usuario: usuario, carpetaPersonal: carpetaPersonal)
    }
}
