//
//  IdentificarModelo+Vista.swift — archivo local: identificación y plan de importación
//
//  Muestra el trabajo de identificación del backend `identificar` (`identificar`):
//  progreso del sha256, cabecera del modelo identificado, ficha de confianza si hubo
//  coincidencia exacta, y el plan de importación con las acciones del plan y la huella
//  de cada acción visible. La importación nunca se ejecuta sin tocar un botón visible
//  con la huella de esa acción impresa a su lado.
//
import GestorModelosCore
import SwiftUI

struct IdentificarModelo: View {
    @Environment(AlmacenApp.self) private var almacen
    @State private var accionImportacionPendiente: String?

    private var identificar: AlmacenIdentificar { almacen.identificar }
    private var trabajo: TrabajoIdentificacion? { identificar.trabajo }
    private var resultado: ResultadoIdentificacion? { identificar.resultado }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            cabecera
            switch identificar.fase {
            case .inactivo:
                EmptyView()
            case .identificando:
                progresoBloque
            case .importando:
                progresoBloque
            case .listo:
                contenidoListo
            case .error(let motivo):
                EstadoSinDatos(titulo: TextosZona02b.texto("zona02b.identificarmodelovistaswift.001"),
                               causa: motivo, esError: true) {
                    Task { await identificar.iniciar(ruta: identificar.ruta) }
                }
            }
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .dialogoBrida(
            TextosZona02b.texto("zona02b.identificarmodelovistaswift.002"),
            isPresented: Binding(
                get: { accionImportacionPendiente != nil },
                set: { if !$0 { accionImportacionPendiente = nil } }
            ),
            mensaje: mensajeConfirmacionImportacion,
            confirmar: AccionDialogoBrida(titulo: TextosZona02b.texto("zona02b.identificarmodelovistaswift.003"), destructiva: false) {
                guard let accion = accionImportacionPendiente else { return }
                accionImportacionPendiente = nil
                guard let plan = identificar.plan,
                      let huella = plan.huellasPorAccion[accion], !huella.isEmpty,
                      let nombreAccion = AccionFirmableBrida.identificacionImportar(accion) else { return }
                Task { await identificar.importar(accion: accion, confirmacion: .trasClicExplicito(
                    accion: nombreAccion, huella: huella
                )) }
            }
        )
    }

    // MARK: - Cabecera

    private var cabecera: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.informacion).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.identificarmodelovistaswift.004"))
                Text(rutaArchivo)
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
                    .seleccionBrida()
            }
            Spacer(minLength: 0)
        }
    }

    private var rutaArchivo: String {
        let ruta = identificar.ruta
        return ruta.isEmpty ? TextosZona02b.texto("zona02b.identificarmodelovistaswift.005") : ruta
    }

    // MARK: - Identificando

    private var progresoBloque: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .center, spacing: Estilo.espacioControl) {
                OrbesPensamiento(activo: true)
                VStack(alignment: .leading, spacing: 2) {
                    EtiquetaBrida(TextosZona02b.texto("zona02b.identificarmodelovistaswift.006"))
                    Text(trabajo?.paso ?? TextosZona02b.texto("zona02b.identificarmodelovistaswift.007"))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if let trabajo, trabajo.cancelable, !trabajo.terminado {
                    Button(TextosZona02b.texto("zona02b.identificarmodelovistaswift.008")) {
                        Task { await identificar.cancelar() }
                    }
                    .buttonStyle(.bridaSecundario)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.identificarmodelovistaswift.009"))
                }
            }
            barraProgreso
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var barraProgreso: some View {
        if let fraccion = trabajo?.progresoFraccion, let hechos = trabajo?.hechos, let total = trabajo?.total {
            BarraCapacidad(fraccion: fraccion, tinte: Estilo.acento, altura: 5,
                           etiquetaAccesible: TextosZona02b.texto("zona02b.identificarmodelovistaswift.010"))
            HStack {
                Spacer(minLength: 0)
                Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.058", [FormatoNumeros.bytes(hechos), FormatoNumeros.bytes(total)]))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        } else if let trabajo, let hechos = trabajo.hechos {
            HStack {
                Spacer(minLength: 0)
                Text("\(FormatoNumeros.bytes(hechos))")
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }

    // MARK: - Listo

    @ViewBuilder
    private var contenidoListo: some View {
        if let resultado {
            cabeceraIdentificado(resultado)
            fichaBloque(resultado)
            planBloque(resultado.plan)
            importarBloque
        } else {
            Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.011"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
        }
    }

    private func cabeceraIdentificado(_ r: ResultadoIdentificacion) -> some View {
        bloque(TextosZona02b.texto("zona02b.identificarmodelovistaswift.012")) {
            FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.013"), rutaArchivo, anchoClave: 112)
            FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.014"), r.descripcion.formato.uppercased())
            if let familia = r.descripcion.familia, !familia.isEmpty {
                FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.015"), familia)
            }
            if let arquitectura = r.descripcion.arquitectura, !arquitectura.isEmpty {
                FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.016"), arquitectura)
            }
            if let cuantizacion = r.descripcion.cuantizacion, !cuantizacion.isEmpty {
                FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.017"), cuantizacion)
            }
            if let contexto = r.descripcion.contexto {
                FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.018"), FormatoNumeros.contexto(contexto))
            }
            if let bytes = r.bytes, bytes > 0 {
                FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.019"), FormatoNumeros.bytes(bytes))
            }
            FilaClaveValor("sha256", String(r.sha256.prefix(24)) + "…")
        }
    }

    private func bloque<Contenido: View>(_ titulo: String, @ViewBuilder _ contenido: () -> Contenido) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ReglaBrida()
            EtiquetaBrida(titulo).padding(.top, Estilo.espacioControl)
            contenido()
        }
    }

    // MARK: - Ficha

    @ViewBuilder
    private func fichaBloque(_ r: ResultadoIdentificacion) -> some View {
        if let referencia = r.referencia {
            bloque(TextosZona02b.texto("zona02b.identificarmodelovistaswift.020", [String(describing: (referencia.proveedor.capitalized))])) {
                if referencia.proveedor == "hf" {
                    FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.021"), referencia.repo ?? TextosZona02b.texto("zona02b.identificarmodelovistaswift.022"))
                    if let revision = referencia.revision {
                        FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.023"), String(revision.prefix(12)) + "…")
                    }
                    if let archivo = referencia.archivo {
                        FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.013"), archivo)
                    }
                    if let gated = referencia.gated, gated {
                        FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.024"), TextosZona02b.texto("zona02b.identificarmodelovistaswift.025"))
                    }
                } else {
                    FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.026"), referencia.nombre ?? referencia.modeloId ?? TextosZona02b.texto("zona02b.identificarmodelovistaswift.022"))
                    if let tipo = referencia.tipo { FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.027"), tipo) }
                    if let base = referencia.base { FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.028"), base) }
                    if let version = referencia.versionId { FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.029"), version) }
                }
                Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.030"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            bloque(TextosZona02b.texto("zona02b.identificarmodelovistaswift.031")) {
                Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.032"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                if !r.descripcion.pistasRepo.isEmpty {
                    FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.033"), r.descripcion.pistasRepo.joined(separator: " · "))
                }
                Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.034"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Plan de importación

    private func planBloque(_ plan: PlanImportacion) -> some View {
        bloque(TextosZona02b.texto("zona02b.identificarmodelovistaswift.035")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.036"), plan.destino, anchoClave: 90)
                if plan.destinoExiste {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                        IconoPixel(.aviso).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                        Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.037"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(Array(plan.efectos.enumerated()), id: \.offset) { _, efecto in
                    Text("· \(efecto)").font(Estilo.mono(11)).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !plan.huella.isEmpty {
                    FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.038"), plan.huella, anchoClave: 90)
                }
                accionesAcciones(plan)
                Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.039"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .id("plan-importacion")
        }
    }

    @ViewBuilder
    private func accionesAcciones(_ plan: PlanImportacion) -> some View {
        if plan.acciones.isEmpty {
            Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.040"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        } else {
            HStack(spacing: Estilo.espacioControl) {
                if plan.acciones.contains("enlazar") {
                    Button(TextosZona02b.texto("zona02b.identificarmodelovistaswift.041", [String(describing: (almacen.nombreAlmacenamiento.en))])) {
                        accionImportacionPendiente = "enlazar"
                    }
                    .buttonStyle(.bridaPrimario)
                    .disabled(!puedeImportar(plan))
                    .accessibilityLabel(TextosZona02b.texto("zona02b.identificarmodelovistaswift.042", [String(describing: (almacen.nombreAlmacenamiento.en))]))
                }
                if plan.acciones.contains("mover") {
                    Button(TextosZona02b.texto("zona02b.identificarmodelovistaswift.043", [String(describing: (almacen.nombreAlmacenamiento.a))])) {
                        accionImportacionPendiente = "mover"
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(!puedeImportar(plan))
                    .accessibilityLabel(TextosZona02b.texto("zona02b.identificarmodelovistaswift.044", [String(describing: (almacen.nombreAlmacenamiento.a))]))
                }
                if plan.acciones.contains("copiar") {
                    Button(TextosZona02b.texto("zona02b.identificarmodelovistaswift.045")) {
                        accionImportacionPendiente = "copiar"
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(!puedeImportar(plan))
                    .accessibilityLabel(TextosZona02b.texto("zona02b.identificarmodelovistaswift.046"))
                }
            }
        }
    }

    private func puedeImportar(_ plan: PlanImportacion) -> Bool {
        identificar.estadoImportar != .enCurso
            && identificar.estadoImportar != .aceptado
            && !plan.destinoExiste
    }

    // MARK: - Importación

    private var importarBloque: some View {
        Group {
            if identificar.estadoImportar != .inactivo {
                bloque(TextosZona02b.texto("zona02b.identificarmodelovistaswift.047")) {
                    importarContenido
                }
            }
        }
    }

    @ViewBuilder
    private var importarContenido: some View {
        switch identificar.estadoImportar {
        case .inactivo:
            EmptyView()
        case .enCurso:
            if let trabajoImportar = identificar.trabajoImportar {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.enCurso).foregroundStyle(Estilo.acento).accessibilityHidden(true)
                    Text(trabajoImportar.paso ?? TextosZona02b.texto("zona02b.identificarmodelovistaswift.048"))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                    Spacer(minLength: 0)
                    if trabajoImportar.cancelable {
                        Button(TextosZona02b.texto("zona02b.identificarmodelovistaswift.049")) {
                            Task { await identificar.cancelarImportacion() }
                        }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02b.texto("zona02b.identificarmodelovistaswift.050"))
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.enCurso).foregroundStyle(Estilo.acento).accessibilityHidden(true)
                    Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.048")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                }
            }
        case .aceptado:
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.enCurso).foregroundStyle(Estilo.acento).accessibilityHidden(true)
                Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.051"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
            }
        case .completado:
            if let r = identificar.resultadoImportar {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.052")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                        FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.036"), r.destino, anchoClave: 90)
                        FilaClaveValor(TextosZona02b.texto("zona02b.identificarmodelovistaswift.053"), r.accion, anchoClave: 90)
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.aplicado).foregroundStyle(Estilo.estadoActivo).accessibilityHidden(true)
                    Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.054")).font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
                }
            }
        case .error(let motivo):
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.error).foregroundStyle(Estilo.estadoError).accessibilityHidden(true)
                Text(motivo).font(Estilo.cuerpo).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .obsoleto(let motivo):
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
                Text(TextosZona02b.texto("zona02b.identificarmodelovistaswift.055", [String(describing: (motivo))]))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.estadoTrabajando)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var mensajeConfirmacionImportacion: String {
        guard let plan = resultado?.plan,
              let accion = accionImportacionPendiente,
              let huella = plan.huellasPorAccion[accion], !huella.isEmpty else {
            return TextosZona02b.texto("zona02b.identificarmodelovistaswift.056")
        }
        return TextosZona02b.texto("zona02b.identificarmodelovistaswift.057", [String(describing: (accion)), String(describing: (plan.destino)), String(describing: (huella))])
    }
}

private extension String {
    var capitalized: String { prefix(1).uppercased() + dropFirst() }
}
