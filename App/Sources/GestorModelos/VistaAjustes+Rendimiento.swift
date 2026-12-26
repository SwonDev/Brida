//
//  VistaAjustes+Rendimiento.swift — perfiles Económico, Equilibrado y Máximo
//
//  Cada perfil muestra su reserva de memoria, su presupuesto y el plan de sus modelos
//  (contexto, peticiones y motor, con la memoria prevista antes y después). Aplicar y
//  revertir son acciones reversibles; los valores fijados en un modelo no cambian, y se dice quién los fijó.
//  Debajo, lo que ocupa todo lo que tiene un modelo en la memoria, también lo que no abrió Brida, quién espera sitio y
//  lo que Brida ajustó por el uso.
//

import GestorModelosCore
import SwiftUI

struct RendimientoAjustesVista: View {
    @State private var almacen: AlmacenPerfilesRendimiento
    @State private var seleccionado: IdPerfilRendimiento?
    @State private var tareaCambio: Task<Void, Never>?
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    private static let modelosVisibles = 8

    init(almacen: AlmacenPerfilesRendimiento = AlmacenPerfilesRendimiento()) {
        _almacen = State(initialValue: almacen)
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("rendimiento.titulo"),
                   nota: TextosZona02c.t("rendimiento.nota")) {
            switch almacen.fase {
            case .cargando:
                EstadoCargando(seccion: TextosZona02c.t("rendimiento.cargando"), forma: TextosZona02c.formaCarga("rendimiento.cargando"))
            case let .error(mensaje):
                Text(mensaje)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            case .listo:
                if let informe = almacen.informe {
                    if let aviso = almacen.aviso {
                        Text(aviso)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    contenido(informe)
                }
            }
        }
        .anclaAjuste("rendimiento.panel")
        .task { await LecturaAlEntrar.leer(almacen) { await almacen.cargar() } }
        .task { await app?.ponerseAlDia() }
        // El presupuesto y las esperas cambian con lo que está cargado.
        .onChange(of: app?.enMarcha.map { $0.modelos.map(\.id) + $0.ajenos.map(\.nombre) }) { _, _ in Task { await almacen.releer() } }
        .onDisappear {
            tareaCambio?.cancel()
            tareaCambio = nil
        }
    }

    private func contenido(_ informe: InformePerfilesRendimiento) -> some View {
        let vista = seleccionado ?? IdPerfilRendimiento(rawValue: informe.activo) ?? .equilibrado
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            ForEach(informe.perfiles) { perfil in
                FilaAjusteBrida(perfil.nombre) {
                    filaPerfil(perfil, activo: perfil.id == informe.activo, vista: vista == IdPerfilRendimiento(rawValue: perfil.id))
                }
            }
            if informe.previoDisponible {
                FilaAjusteBrida(TextosZona02c.t("rendimiento.ultimo-cambio")) {
                Button(TextosZona02c.t("rendimiento.revertir")) { tareaCambio = Task { _ = await almacen.revertir() } }
                        .buttonStyle(EstiloBotonBrida(tipo: .secundario))
                        .disabled(almacen.ocupado)
                }
            }
            if let perfil = informe.perfiles.first(where: { $0.id == vista.rawValue }) {
                planModelos(perfil)
            }
            if let convivencia = informe.convivencia { enMemoria(convivencia, informe) }
            if let autoajuste = informe.autoajuste { aprendido(autoajuste, informe) }
        }
        .etiquetasAjusteAlineadas()
    }

    /// Todo lo que tiene un modelo en la memoria, con lo que ocupa ahora. Lo dice la lectura común, la misma que suman
    /// Inicio y el Inventario; el informe pone el presupuesto, por qué se ajustó un modelo y quién espera.
    private func enMemoria(_ convivencia: ConvivenciaRendimiento, _ informe: InformePerfilesRendimiento) -> some View {
        let resumen = app?.enMarcha.map(ResumenEnMarcha.init)
        let suma = resumen?.memoriaGib ?? 0
        let cabe = suma <= convivencia.presupuestoGib
        let motivos = Dictionary(convivencia.modelos.map { ($0.id, $0.motivo) }, uniquingKeysWith: { primero, _ in primero })
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline) {
                EtiquetaBrida(TextosZona02c.t("rendimiento.convivencia")).accessibilityAddTraits(.isHeader)
                Spacer(minLength: Estilo.espacioControl)
                Text(Self.ocupado(resumen, paraModelosGib: convivencia.presupuestoGib))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis).monospacedDigit()
            }
            BarraCapacidad(fraccion: resumen?.fraccion(paraModelosGib: convivencia.presupuestoGib) ?? 0,
                           tinte: cabe ? Estilo.estadoActivo : Estilo.estadoError, altura: 4)
            if !cabe {
                Text(TextosZona02c.t("rendimiento.convivencia-excede"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let resumen {
                if resumen.vacio, convivencia.esperas.isEmpty {
                    Text(TextosZona02c.t("rendimiento.convivencia-vacia"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                ForEach(resumen.encendidos) { modelo in
                    filaConMotivo(informe.nombre(de: modelo.id), Self.memoria(modelo.memoriaGib), motivos[modelo.id] ?? nil)
                }
                ForEach(resumen.servicios) { modelo in
                    filaConMotivo(NombreModelo.visible(modelo.nombre).nombre, Self.memoria(modelo.memoriaGib),
                                  modelo.tipo.map { PresentacionModalidad.titulo($0) })
                }
                ForEach(Array(resumen.ajenos.enumerated()), id: \.offset) { _, programa in
                    filaConMotivo(HuecoMemoria.nombre(programa), Self.memoria(programa.memoriaGib),
                                  TextosZona02c.t(programa.deBrida ? "rendimiento.creando" : "rendimiento.ajeno"))
                }
            }
            ForEach(convivencia.esperas) { espera in
                filaConMotivo(informe.nombre(de: espera.id), TextosZona02c.t("rendimiento.espera"), espera.motivo)
            }
        }
        .padding(.top, Estilo.espacioGrupo)
    }

    /// «51 de 93 GB»; sin nada cargado, cuánto hay para modelos, y sin haberlo leído, que no se sabe.
    static func ocupado(_ resumen: ResumenEnMarcha?, paraModelosGib: Double) -> String {
        guard let resumen, !resumen.incompleta || resumen.memoriaGib > 0 else { return TextosZona02c.t("rendimiento.sin-medir") }
        return resumen.memoria(paraModelosGib: paraModelosGib)
            ?? TextosZona02c.t("rendimiento.fila-perfil", FormatoNumeros.gib(paraModelosGib))
    }

    private static func memoria(_ gib: Double?) -> String {
        gib.map { FormatoNumeros.gib($0) } ?? TextosZona02c.t("rendimiento.sin-medir")
    }

    private func filaConMotivo(_ nombre: String, _ valor: String, _ motivo: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(nombre).font(Estilo.ayuda).foregroundStyle(Estilo.texto)
                Spacer(minLength: Estilo.espacioControl)
                Text(valor).font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
            }
            if let motivo {
                Text(motivo).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func aprendido(_ autoajuste: AutoajusteRendimiento, _ informe: InformePerfilesRendimiento) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02c.t("rendimiento.aprendido")).accessibilityAddTraits(.isHeader)
            if autoajuste.modelos.isEmpty {
                Text(TextosZona02c.t("rendimiento.aprendido-vacio"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(autoajuste.ajustados, id: \.self) { id in
                VStack(alignment: .leading, spacing: 2) {
                    Text(informe.nombre(de: id)).font(Estilo.ayuda).foregroundStyle(Estilo.texto)
                    AjustesAprendidosVista(modelo: id, nombre: informe.nombre(de: id), autoajuste: autoajuste,
                                           ocupado: almacen.ocupado) { accion in
                        tareaCambio = Task { _ = await almacen.ajustar(accion) }
                    }
                }
            }
        }
        .padding(.top, Estilo.espacioGrupo)
    }

    private func filaPerfil(_ perfil: PerfilInformeRendimiento, activo: Bool, vista: Bool) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TextosZona02c.t("rendimiento.fila-perfil", FormatoNumeros.gib(perfil.presupuestoGib.rounded())))
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                if let apps = perfil.paraAppsGib {
                    Text(TextosZona02c.t("rendimiento.para-apps", FormatoNumeros.gib(apps)))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
            }
            Button(TextosZona02c.t("rendimiento.ver")) { seleccionado = IdPerfilRendimiento(rawValue: perfil.id) }
                .buttonStyle(EstiloBotonBrida(tipo: .secundario))
                .disabled(vista)
            if activo {
                Text(TextosZona02c.t("rendimiento.activo")).font(Estilo.ayuda).foregroundStyle(Estilo.texto)
            } else {
                Button(TextosZona02c.t("rendimiento.aplicar")) {
                    guard let id = IdPerfilRendimiento(rawValue: perfil.id) else { return }
                    tareaCambio = Task { _ = await almacen.aplicar(id) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(almacen.ocupado)
            }
        }
    }

    @ViewBuilder
    private func planModelos(_ perfil: PerfilInformeRendimiento) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ReglaBrida()
            if perfil.modelos.isEmpty {
                Text(TextosZona02c.t("rendimiento.sin-modelos"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .padding(.vertical, Estilo.espacioControl)
            }
            ForEach(perfil.modelos.prefix(Self.modelosVisibles)) { modelo in
                filaModelo(modelo, presupuesto: perfil.presupuestoGib)
                ReglaBrida()
            }
            if perfil.modelos.count > Self.modelosVisibles {
                Text(TextosZona02c.t("rendimiento.y-mas", String(perfil.modelos.count - Self.modelosVisibles)))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .padding(.vertical, Estilo.espacioControl)
            }
        }
    }

    private func filaModelo(_ modelo: PlanModeloRendimiento, presupuesto: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(NombreModelo.visible(modelo.nombre).nombre).font(Estilo.ayuda).foregroundStyle(Estilo.texto)
            if modelo.sinDato {
                Text(TextosZona02c.t("rendimiento.sin-pesos"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            } else {
                Text(Self.cambios(modelo))
                    .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                if let aviso = Self.peorCaso(modelo, presupuesto: presupuesto) {
                    Text(aviso)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.estadoTrabajando)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if modelo.motorFuente == "medido", let motor = modelo.motor, motor != modelo.motorActual {
                Text(TextosZona02c.t("rendimiento.motor-medido", motor))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            if let velocidad = Self.textoVelocidad(modelo) {
                Text(velocidad)
                    .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
            }
            ForEach(Self.fijados(modelo), id: \.self) { linea in
                Text(linea).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Estilo.espacioControl)
    }

    /// Lo que el perfil no cambia, por quién lo fijó. De lo que no consta, se dice dónde está y no quién fue.
    static func fijados(_ modelo: PlanModeloRendimiento) -> [String] {
        OrigenAjuste.allCases.compactMap { quien in
            let campos = modelo.fijado(por: quien).map(nombreCampo)
            guard !campos.isEmpty else { return nil }
            let clave = switch quien {
            case .persona: "rendimiento.fijado-por-ti"
            case .brida: "rendimiento.fijado-por-brida"
            case .sinSaber: "rendimiento.fijado-en-ajustes"
            }
            return TextosZona02c.t(clave, campos.joined(separator: ", "))
        }
    }

    /// Nombre visible de cada valor fijable; las claves internas no salen a la pantalla.
    static func nombreCampo(_ clave: String) -> String {
        switch clave {
        case "contexto": TextosZona02c.t("rendimiento.campo-contexto")
        case "parallel_slots": TextosZona02c.t("rendimiento.campo-peticiones")
        case "motor_elegido": TextosZona02c.t("rendimiento.campo-motor")
        case "max_memoria", "guardia_gb": TextosZona02c.t("rendimiento.campo-memoria")
        case "cache_type_k": TextosZona02c.t("rendimiento.campo-cache")
        default: clave
        }
    }

    /// Velocidad del plan frente a la medida; sin las dos no hay nada que comparar.
    static func textoVelocidad(_ modelo: PlanModeloRendimiento) -> String? {
        if modelo.sinDato { return nil }
        guard let delta = modelo.deltaBenchPct, let antes = modelo.tokSActual, let ahora = modelo.tokSPlan else { return nil }
        let signo = delta >= 0 ? "+" : "−"
        return TextosZona02c.t("rendimiento.velocidad", decimal(antes), decimal(ahora), signo + decimal(abs(delta)))
    }

    private static func decimal(_ valor: Double) -> String {
        FormatoNumeros.decimal(valor, fraccion: 0...1)
    }

    /// `cabe` se calcula con todas las peticiones y su contexto llenos a la vez. No dice si el modelo carga, así que se
    /// cuenta como lo que es: el peor caso, con lo que pediría y lo que hay.
    static func peorCaso(_ modelo: PlanModeloRendimiento, presupuesto: Double) -> String? {
        guard modelo.cabe == false else { return nil }
        guard let memoria = modelo.memoriaGib, memoria > presupuesto else {
            return TextosZona02c.t("rendimiento.peor-caso-tope")
        }
        let (pide, hay) = (FormatoNumeros.gib(memoria), FormatoNumeros.gib(presupuesto))
        return modelo.slots > 1
            ? TextosZona02c.t("rendimiento.peor-caso", FormatoNumeros.entero(modelo.slots), pide, hay)
            : TextosZona02c.t("rendimiento.peor-caso-una", pide, hay)
    }

    /// Solo lo que el perfil cambiaría en el modelo.
    static func cambios(_ modelo: PlanModeloRendimiento) -> String {
        func cambio(_ clave: String, _ antes: String, _ despues: String) -> String? {
            antes == despues ? nil : TextosZona02c.t(clave, antes, despues)
        }
        let lista = [
            cambio("rendimiento.cambio-contexto", FormatoNumeros.contexto(modelo.contextoActual), FormatoNumeros.contexto(modelo.contexto)),
            cambio("rendimiento.cambio-peticiones", FormatoNumeros.entero(modelo.slotsActual), FormatoNumeros.entero(modelo.slots)),
            modelo.memoriaActualGib.flatMap { antes in
                modelo.memoriaGib.flatMap { cambio("rendimiento.cambio-memoria", FormatoNumeros.gib(antes), FormatoNumeros.gib($0)) }
            },
        ].compactMap(\.self)
        return lista.isEmpty ? TextosZona02c.t("rendimiento.sin-cambios") : lista.joined(separator: " · ")
    }
}

// MARK: - Índice de búsqueda de Ajustes

extension FichaIndiceAjustes {
    static var rendimiento: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "rendimiento", titulo: TextosZona02c.t("rendimiento.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "rendimiento.panel", control: TextosZona02c.t("rendimiento.titulo"),
                    terminos: ["perfil", "rendimiento", "economico", "equilibrado", "maximo", "memoria",
                               "reserva", "contexto", "concurrencia", "peticiones", "motor", "revertir", "aprendido", "uso", "deshacer"]),
            ])
    }
}
