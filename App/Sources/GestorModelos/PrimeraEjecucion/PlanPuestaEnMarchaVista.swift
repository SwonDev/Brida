//
//  PlanPuestaEnMarchaVista.swift — qué se descarga, cuánto ocupa y qué licencias se aceptan
//
//  La misma pieza en la puesta en marcha y en «Instalar lo que falta». Mirarla no descarga nada.
//

import GestorModelosCore
import SwiftUI

struct PlanPuestaEnMarchaVista<AlFinal: View>: View {
    let propuesta: PropuestaPuestaEnMarcha
    /// Lo que se instala con el mismo sí y no está en el plan: OMP y Tern en la puesta en marcha.
    let ademas: PesoDescarga
    /// Cómo se llama eso mismo, para «Detalles».
    var nombres: NombresDelPrincipal?
    @Environment(AlmacenApp.self) private var app
    @Environment(EstadoSecciones.self) private var navegacion: EstadoSecciones?
    @Environment(\.cerrarBrida) private var cerrar
    @State private var cambiandoCarpeta = false
    @ViewBuilder let alFinal: AlFinal

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioSeccion) {
            switch propuesta.fase {
            case .calculando:
                EstadoCargando(seccion: TextosZona02b.texto("zona02b.puestaenmarcha.calculando"), forma: .lineas)
            case let .error(causa):
                EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.puestaenmarcha.plan-error"), causa: causa, esError: true) {
                    Task { await propuesta.calcular() }
                }
            case let .lista(plan):
                contenido(plan)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .hojaBrida(isPresented: $cambiandoCarpeta, titulo: TextosZona02b.texto("zona02b.puestaenmarcha.cambiar-carpeta")) {
            VistaAsistentePrimeraEjecucion()
        }
        .onChange(of: cambiandoCarpeta) { _, abierta in
            if !abierta { Task { await propuesta.calcular() } }
        }
    }

    @ViewBuilder
    private func contenido(_ plan: PlanPuestaEnMarcha) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(plan.modelos) { modelo in
                filaModelo(modelo, usos: plan.capacidades.filter { $0.estado == .porInstalar && $0.modelo == modelo.nombre })
                ReglaBrida()
            }
            ForEach(plan.capacidades.filter { $0.estado != .porInstalar }, id: \.id) { capacidad in
                filaSinDescarga(capacidad)
                ReglaBrida()
            }
        }
        if plan.pendiente {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                totales(plan)
                if !plan.cabe { avisoNoCabe(plan) }
                alFinal
                detalles(plan)
            }
        } else {
            alFinal
        }
        if plan.capacidades.allSatisfy({ $0.estado == .noCabe }) {
            Text(TextosZona02b.texto("zona02b.puestaenmarcha.nada-cabe")).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        }
        licencias
    }

    // MARK: - Filas

    private func filaModelo(_ modelo: PlanPuestaEnMarcha.Modelo, usos: [PlanPuestaEnMarcha.Capacidad]) -> some View {
        fila(icono: usos.first?.id.uso.icono ?? .modeloGenerico,
             titulo: usos.map(\.id.uso.titulo).joined(separator: " · ")) {
            Text(modelo.nombre).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
            if modelo.reutilizadoBytes > 0 {
                Text(modelo.faltaBytes == 0
                     ? TextosZona02b.texto("zona02b.puestaenmarcha.reutilizado-entero")
                     : TextosZona02b.texto("zona02b.puestaenmarcha.reutilizado", [FormatoNumeros.bytes(modelo.reutilizadoBytes)]))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(usos.filter { !$0.opciones.isEmpty }, id: \.id) { eleccion($0, conNombre: usos.count > 1) }
        } final: {
            Text(FormatoNumeros.bytes(modelo.faltaBytes)).font(Estilo.mono(12)).monospacedDigit()
                .foregroundStyle(Estilo.texto)
        }
    }

    /// Cambiar entre el modelo más ligero y el más capaz, con lo que ocupa cada uno.
    private func eleccion(_ uso: PlanPuestaEnMarcha.Capacidad, conNombre: Bool) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if conNombre {
                Text(uso.id.uso.titulo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            SelectorBrida(opciones: uso.opciones.reversed().map { ($0.id, PresentacionOpcion.texto($0)) },
                          seleccion: Binding(get: { uso.opciones.first(where: \.elegida)?.id ?? .capaz },
                                             set: { nueva in Task { await propuesta.preferir(nueva, para: uso.id) } }),
                          etiquetaAccesible: TextosZona02b.texto("zona02b.puestaenmarcha.que-modelo", [uso.id.uso.titulo]))
            Text(PresentacionOpcion.explicacion(uso.id)).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Estilo.espacioMicro)
        .disabled(propuesta.recalculando)
        .accessibilityIdentifier("puesta-en-marcha.modelo.\(uso.id.rawValue)")
    }

    /// Con qué funciona, de quién es y dónde se guarda. Quien solo quiere empezar no lo necesita.
    private func detalles(_ plan: PlanPuestaEnMarcha) -> some View {
        DesplegableBrida(TextosZona02b.texto("zona02b.puestaenmarcha.detalles"), secundario: true) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                ForEach(plan.modelos) { modelo in
                    FlujoBrida(espacio: Estilo.espacioControl) {
                        Text(TextosZona02b.texto("zona02b.puestaenmarcha.licencia-del-modelo", [modelo.nombre]))
                            .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        EnlaceLicencia(nombre: modelo.licencia.nombre, url: modelo.licencia.url)
                        if let aviso = modelo.licencia.aviso, !aviso.isEmpty {
                            Text(aviso).font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !plan.motores.isEmpty {
                    Text(TextosZona02b.texto("zona02b.puestaenmarcha.funciona-con", [
                        plan.motores.map(\.nombre).joined(separator: ", "),
                        FormatoNumeros.bytes(plan.motores.reduce(0) { $0 + $1.descargaBytes })]))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                nombres
                if plan.cabe { sitio(plan) }
            }
        }
        .accessibilityIdentifier("puesta-en-marcha.detalles")
    }

    /// Lo que no se descarga: ya funciona, no cabe en la memoria o depende de una licencia que no se acepta.
    private func filaSinDescarga(_ capacidad: PlanPuestaEnMarcha.Capacidad) -> some View {
        let lista = capacidad.estado == .lista
        let motivo = switch capacidad.estado {
        case .lista, .porInstalar:
            TextosZona02b.texto("zona02b.puestaenmarcha.ya-funciona", [capacidad.modelo ?? "Brida"])
        case .noCabe:
            capacidad.memoriaMinimaGiB.map {
                TextosZona02b.texto("zona02b.puestaenmarcha.memoria-minima", [FormatoNumeros.gib($0.rounded(.up))])
            } ?? TextosZona02b.texto("zona02b.puestaenmarcha.sin-memoria")
        case .licenciaRechazada:
            TextosZona02b.texto("zona02b.puestaenmarcha.sin-licencia")
        case .noPermitidaEnRegion:
            TextosZona02b.texto("zona02b.puestaenmarcha.no-permitida-region")
        }
        return fila(icono: capacidad.id.uso.icono, titulo: capacidad.id.uso.titulo) {
            Text(motivo).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        } final: {
            InsigniaBrida(lista ? TextosZona02b.texto("zona02b.puestaenmarcha.insignia-lista")
                                : TextosZona02b.texto("zona02b.puestaenmarcha.insignia-no"),
                          tono: lista ? .activo : .bloqueado)
        }
    }

    private func fila<Detalle: View, Final: View>(icono: IconoBrida, titulo: String,
                                                  @ViewBuilder detalle: () -> Detalle,
                                                  @ViewBuilder final: () -> Final) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            IconoPixel(icono, tamano: .grande).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .fixedSize(horizontal: false, vertical: true)
                detalle()
            }
            Spacer(minLength: Estilo.espacioControl)
            final()
        }
        .padding(.vertical, Estilo.espacioGrupo)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Totales y sitio

    private func totales(_ plan: PlanPuestaEnMarcha) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioSeccion) {
            dato(TextosZona02b.texto("zona02b.puestaenmarcha.se-descarga"), plan.descargaBytes + ademas.descarga)
            dato(TextosZona02b.texto("zona02b.puestaenmarcha.ocupara"), plan.ocupaBytes + ademas.ocupa)
            if let libre = plan.disponibleBytes {
                dato(TextosZona02b.texto("zona02b.puestaenmarcha.libre"), libre)
            }
            Spacer(minLength: 0)
        }
    }

    /// Dónde se guarda, con el botón que lo cambia. Si no cabe, sale a la vista junto al aviso.
    private func sitio(_ plan: PlanPuestaEnMarcha) -> some View {
        FlujoBrida(espacio: Estilo.espacioControl) {
            Text(plan.bibliotecaPorCrear.map {
                TextosZona02b.texto("zona02b.puestaenmarcha.se-guarda-en-este-mac", [$0.abreviandoCarpetaPersonal])
            } ?? TextosZona02b.texto("zona02b.puestaenmarcha.se-guarda-en", [app.nombreAlmacenamiento.enFrase]))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
            Button(TextosZona02b.texto("zona02b.puestaenmarcha.cambiar-carpeta-boton")) { cambiandoCarpeta = true }
                .buttonStyle(.bridaSecundario)
        }
    }

    private func dato(_ titulo: String, _ bytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(FormatoNumeros.bytes(bytes)).font(Estilo.valorTarjeta).monospacedDigit().foregroundStyle(Estilo.texto)
            Text(titulo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
        .accessibilityElement(children: .combine)
    }

    private func avisoNoCabe(_ plan: PlanPuestaEnMarcha) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(plan.motivo == "almacenamiento"
                     ? TextosZona02b.texto("zona02b.puestaenmarcha.sin-almacenamiento")
                     : TextosZona02b.texto("zona02b.puestaenmarcha.sin-espacio", [FormatoNumeros.bytes(plan.faltanBytes)]))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if plan.motivo == "espacio", let navegacion {
                BotonLiberarEspacio(navegacion: navegacion) { cerrar() }
            }
            sitio(plan)
        }
    }

    // MARK: - Licencias

    @ViewBuilder
    private var licencias: some View {
        let porAceptar = propuesta.porAceptar
        if !porAceptar.isEmpty || !propuesta.rechazadas.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                if !porAceptar.isEmpty {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(TextosZona02b.cantidad(porAceptar.count, uno: "zona02b.puestaenmarcha.licencia-una",
                                                    varios: "zona02b.puestaenmarcha.licencias-varias"))
                            .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                            .accessibilityAddTraits(.isHeader)
                        Text(TextosZona02b.texto("zona02b.puestaenmarcha.licencias-detalle"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(porAceptar) { filaLicencia($0) }
                }
                ForEach(propuesta.rechazadas) { filaRechazada($0) }
            }
        }
    }

    private func filaLicencia(_ licencia: PlanPuestaEnMarcha.Licencia) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            Text(TextosZona02b.texto("zona02b.puestaenmarcha.licencia-de", [licencia.nombre, licencia.modelos.joined(separator: ", ")]))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
            Text(licencia.condicion).font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Estilo.espacioGrupo) {
                EnlaceLicencia(nombre: TextosZona02b.texto("zona02b.puestaenmarcha.leer-licencia"), url: licencia.url)
                Button(TextosZona02b.texto("zona02b.puestaenmarcha.no-acepto")) { Task { await propuesta.rechazar(licencia) } }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityHint(TextosZona02b.texto("zona02b.puestaenmarcha.no-acepto-pista"))
            }
        }
    }

    private func filaRechazada(_ licencia: PlanPuestaEnMarcha.Licencia) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(TextosZona02b.texto("zona02b.puestaenmarcha.rechazada", [licencia.nombre]))
                .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02b.texto("zona02b.puestaenmarcha.volver-a-considerar")) { Task { await propuesta.admitir(licencia) } }
                .buttonStyle(.bridaSecundario)
        }
    }
}

/// «Más ligero · 10,3 GB». El nombre del elegido ya está encima.
enum PresentacionOpcion {
    static func texto(_ opcion: PlanPuestaEnMarcha.Opcion) -> String {
        TextosZona02b.texto("zona02b.puestaenmarcha.opcion-\(opcion.id.rawValue)", [FormatoNumeros.bytes(opcion.bytes)])
    }

    /// Qué se gana con cada uno. Para conversar no hay que decidirlo ahora: el otro se ofrece después.
    static func explicacion(_ uso: CapacidadBrida) -> String {
        TextosZona02b.texto(PropuestaPuestaEnMarcha.ligerasDeEntrada.contains(uso)
                            ? "zona02b.puestaenmarcha.que-elegir-conversar" : "zona02b.puestaenmarcha.que-elegir")
    }
}

/// Lleva a Almacenamiento, donde se ve qué ocupa sitio y se quita lo que sobra.
struct BotonLiberarEspacio: View {
    let navegacion: EstadoSecciones
    let alSalir: () -> Void

    var body: some View {
        Button(TextosZona02d.t("espacio.liberar")) {
            if let almacenamiento = Seccion.todasPorId["almacenamiento"] { navegacion.seleccionar(almacenamiento) }
            alSalir()
        }
        .buttonStyle(.bridaSecundario)
        .fixedSize()
        .accessibilityIdentifier("puesta-en-marcha.liberar-espacio")
    }
}

extension PlanPuestaEnMarchaVista where AlFinal == EmptyView {
    init(propuesta: PropuestaPuestaEnMarcha, ademas: PesoDescarga) {
        self.init(propuesta: propuesta, ademas: ademas) { EmptyView() }
    }
}

/// Abre el texto de una licencia en el navegador.
private struct EnlaceLicencia: View {
    let nombre: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                Text(nombre).font(Estilo.descripcion).underline()
                IconoPixel(.abrirFuera).accessibilityHidden(true)
            }
        }
        .foregroundStyle(Estilo.textoEnfasis)
        .accessibilityLabel(TextosZona02b.texto("zona02b.puestaenmarcha.abrir-licencia", [nombre]))
    }
}

/// Por qué no se puede aceptar ahora un plan que por lo demás está listo: sin conexión no hay de dónde bajarlo.
struct MotivoSinAceptar: View {
    let propuesta: PropuestaPuestaEnMarcha
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    /// `nil` si se puede aceptar o si ya lo explica el propio plan.
    static func texto(_ propuesta: PropuestaPuestaEnMarcha?, _ app: AlmacenApp?) -> String? {
        propuesta?.sePuedeAceptar == true ? app?.motivoBloqueo(para: BotonAceptarPlan.necesita) : nil
    }

    var body: some View {
        if let motivo = Self.texto(propuesta, app) {
            Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// El sí de la persona. Un solo botón, y dice qué hace.
struct BotonAceptarPlan: View {
    /// Red. Si hay dónde guardarlo lo dice el plan: en un Mac nuevo la carpeta se crea con este mismo sí.
    static let necesita = AccionAfectable.buscarEnLinea

    let propuesta: PropuestaPuestaEnMarcha
    let instalacion: AlmacenPuestaEnMarcha
    let alEmpezar: () -> Void

    var body: some View {
        Button(titulo) {
            guard let huella = propuesta.plan?.huella else { return }
            let humana = ConfirmacionHumana.trasClicExplicito(accion: AccionFirmableBrida.puestaEnMarcha.rawValue, huella: huella)
            Task { if await instalacion.aceptar(propuesta, confirmacion: humana) { alEmpezar() } }
        }
        .buttonStyle(.bridaPrimario)
        .disabled(!propuesta.sePuedeAceptar || instalacion.ocupado)
        .deshabilitadaPorCondicion(Self.necesita)
        .accessibilityIdentifier("puesta-en-marcha.aceptar")
    }

    private var titulo: String {
        if instalacion.ocupado { return TextosZona02b.texto("zona02b.puestaenmarcha.empezando") }
        return propuesta.porAceptar.isEmpty ? TextosZona02b.texto("zona02b.puestaenmarcha.descargar-e-instalar")
            : TextosZona02b.cantidad(propuesta.porAceptar.count, uno: "zona02b.puestaenmarcha.aceptar-una-e-instalar",
                                     varios: "zona02b.puestaenmarcha.aceptar-varias-e-instalar")
    }
}
