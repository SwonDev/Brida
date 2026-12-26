//
//  TarjetaModelo.swift — tarjeta visual del Inventario
//
//  La caja del estilo con reglas finas: logo del proveedor,
//  modalidades declaradas, memoria y velocidad. Cada cifra lleva debajo de dónde
//  sale; si falta, se dice «Sin dato», cómo conseguirla y no se dibuja barra.
//  Ninguna cifra se estima aquí.
//

import GestorModelosCore
import SwiftUI

/// Reglas puras de la tarjeta: fracciones y textos. Se prueban sin dibujar.
enum PresentacionTarjetaModelo {
    /// Hasta qué punto la memoria declarada llena la RAM del Mac.
    static func fraccionMemoria(ramGib: Double?, totalGib: Double?) -> Double? {
        guard let ramGib, let totalGib, ramGib.isFinite, totalGib.isFinite, ramGib >= 0, totalGib > 0
        else { return nil }
        return min(1, ramGib / totalGib)
    }

    static func textoMemoria(ramGib: Double?, totalGib: Double?) -> String {
        guard let ramGib, ramGib.isFinite, ramGib >= 0 else { return FormatoNumeros.textoCatalogo("formato.sinDato") }
        guard let totalGib, totalGib.isFinite, totalGib > 0 else { return FormatoNumeros.gib(ramGib) }
        return TextosZona02c.t("modelo.memoria-de-total", FormatoNumeros.gib(ramGib), FormatoNumeros.gib(totalGib))
    }

    /// Velocidad relativa al máximo de la lista visible, para comparar de un vistazo.
    static func fraccionVelocidad(tokS: Double?, maximo: Double?) -> Double? {
        guard let tokS, tokS.isFinite, tokS >= 0,
              let maximo, maximo.isFinite, maximo > 0 else { return nil }
        return min(1, tokS / maximo)
    }

    /// De dónde sale la memoria que se enseña: medida en este momento, medida al usarlo o calculada.
    /// `medida` es la hora de la lectura de la que sale la memoria en uso.
    static func procedenciaMemoria(_ fila: FilaModelo, capacidad: ModeloCapacidad?, medida: Date?,
                                   ahora: Date = Date()) -> String? {
        if let reposo = fila.modelo.memoriaEnReposo { return reposo.alContestar() }
        if fila.modelo.ramGib != nil {
            guard let medida else { return TextosZona02c.t("modelo.memoria.medida") }
            return ahora.timeIntervalSince(medida) < ModelosEnMarcha.vigencia
                ? TextosZona02c.t("modelo.memoria.medida-ahora")
                : TextosZona02c.t("modelo.memoria.medida-hace", MarcaFrescura.antiguedad(medida, ahora: ahora))
        }
        guard fila.memoriaPrevistaGib != nil else { return nil }
        let fecha = capacidad?.modeloMemoria.calibrado.map { FormatoNumeros.fecha(texto: $0) }
        let clave = switch capacidad?.modeloMemoria.fuente {
        case "medido", "medido en un contexto": "modelo.memoria.medida"
        case "estimado con una medida previa": "modelo.memoria.medida-previa"
        default: "modelo.memoria.calculada"
        }
        let conFecha = clave == "modelo.memoria.calculada" ? nil : fecha
        return [TextosZona02c.t(clave), conFecha].compactMap { $0 }.joined(separator: " · ")
    }

    /// La memoria de una fila de la lista: la que usa, tal cual; si no se deja medir, dicho igual que en el resumen de
    /// arriba; y la que pediría un modelo parado, con «≈».
    static func memoriaDeLista(_ fila: FilaModelo) -> String? {
        if fila.modelo.activo, fila.modelo.ramGib == nil { return TextosZona02d.t("en-marcha.sin-medir") }
        if let reposo = fila.modelo.memoriaEnReposo { return reposo.corta() }
        return fila.modelo.ramGib.map { FormatoNumeros.gib($0) } ?? fila.memoriaPrevistaGib.map { "≈\(FormatoNumeros.gib($0))" }
    }

    /// Lo mismo, dicho entero para VoiceOver y para la ayuda de la celda.
    static func memoriaDicha(_ fila: FilaModelo) -> String {
        if let reposo = fila.modelo.memoriaEnReposo { return reposo.frase() }
        guard let gib = fila.modelo.activo ? fila.modelo.ramGib : fila.memoriaVisibleGib else { return TextosZona02d.t("inventario.memoria-sin-dato") }
        return TextosZona02c.t(fila.modelo.ramGib == nil ? "modelo.accesible-memoria" : "modelo.accesible-memoria-en-uso", FormatoNumeros.gib(gib))
    }

    /// Motivo corto del tamaño que no se pudo medir; nunca «0 B».
    static func sinMedir(_ motivo: MotivoSinMedir) -> String {
        switch motivo {
        case .ausente: TextosZona02c.t("modelo.disco.ausente")
        case .sinRespuesta: TextosZona02c.t("modelo.disco.sin-respuesta")
        case .sinRuta, .estructural: TextosZona02c.t("modelo.disco.sin-ruta")
        }
    }

    /// Lo que ocupa en disco y la pieza que le falta, o por qué no se sabe; nil mientras se mide.
    static func disco(_ disco: ModeloInventarioGestion?) -> String? {
        guard let disco else { return nil }
        guard let bytes = disco.bytesTotal else { return disco.sinMedir.map(sinMedir) }
        return TextosZona02c.t("modelo.en-disco", FormatoNumeros.bytes(bytes))
    }

    /// Las piezas auxiliares que faltan en disco; sin pesos medidos ya lo dice `disco`.
    static func piezasQueFaltan(_ disco: ModeloInventarioGestion?) -> String? {
        guard let disco, disco.bytesTotal != nil, let faltan = disco.faltan, !faltan.isEmpty else { return nil }
        return faltan.map(sinPieza).joined(separator: " · ")
    }

    static func sinPieza(_ pieza: PiezaAuxiliar) -> String {
        switch pieza {
        case .vision: TextosZona02c.t("modelo.disco.sin-vision")
        case .borrador: TextosZona02c.t("modelo.disco.sin-borrador")
        case .otra: TextosZona02c.t("modelo.disco.sin-pieza")
        }
    }

    /// Por qué no hay velocidad: todavía no se ha medido o Brida no sabe medir este tipo de modelo.
    static func sinVelocidad(_ fila: FilaModelo, clave: String?) -> String {
        TextosZona02c.t(PestanaBenchmark.paraMedir(fila, clave: clave ?? "texto") == nil
            ? "modelo.velocidad-no-medible" : "modelo.sin-dato-velocidad")
    }
}

/// Lo que la tarjeta y la lista dicen y ofrecen sobre encender un modelo. Ningún botón
/// apagado se queda sin su motivo escrito al lado.
struct EncendidoModelo: Equatable {
    var puedeCargar = false
    /// Los modelos que se apagan al cargar este, por su nombre.
    var apaga: [String] = []
    var motivo: String?
    /// El motivo es un fallo de lectura: se ofrece repetirla.
    var reintentable = false

    static func de(cargaManual: Bool, capacidad: ModeloCapacidad?, fase: FaseSeccion,
                   bloqueada: Bool, ejecucion: ModeloEjecutable? = nil,
                   sinMedir: MotivoSinMedir? = nil, hueco: HuecoMemoria = HuecoMemoria()) -> EncendidoModelo {
        if let motivo = sinPesos(sinMedir) { return EncendidoModelo(motivo: motivo) }
        guard cargaManual else { return EncendidoModelo(motivo: sinCargaManual(ejecucion)) }
        if bloqueada { return EncendidoModelo(motivo: TextosZona02c.t("modelo.encendido.lote")) }
        if capacidad?.cabeAhora == true {
            return EncendidoModelo(puedeCargar: true, motivo: TextosZona02c.t("modelo.encendido.solo"))
        }
        if capacidad?.cabeAhora == false {
            let necesita = capacidad?.necesitaGib.map(FormatoNumeros.gib)
            let apaga = PuertaCargaGuardia.apagando(capacidad)
            if !apaga.isEmpty {
                let pide = necesita.map { TextosZona02c.t("modelo.encendido.sin-sitio", $0) }
                return EncendidoModelo(puedeCargar: true, apaga: apaga,
                                       motivo: FormatoNumeros.unirFrases([pide, HacerSitio.queSePierde(apaga)].compactMap { $0 }))
            }
            let pide = necesita.map { TextosZona02c.t("modelo.encendido.no-cabe-necesita", $0) }
                ?? TextosZona02c.t("modelo.encendido.no-cabe")
            return EncendidoModelo(motivo: FormatoNumeros.unirFrases([pide, hueco.consejo(necesitaGib: capacidad?.necesitaGib)]))
        }
        if capacidad == nil, case .error = fase {
            return EncendidoModelo(motivo: TextosZona02c.t("modelo.encendido.sin-lectura"), reintentable: true)
        }
        if capacidad == nil, fase == .cargando {
            return EncendidoModelo(motivo: TextosZona02c.t("modelo.encendido.comprobando"))
        }
        return EncendidoModelo(motivo: TextosZona02c.t("modelo.encendido.sin-veredicto"))
    }

    /// Lo que dice el botón.
    func titulo(_ cargar: String) -> String {
        apaga.isEmpty ? cargar : HacerSitio.cargar(apagando: apaga)
    }

    /// Sin sus pesos a mano, un modelo no se puede encender ni medir; nil si están o los gestiona su motor.
    static func sinPesos(_ motivo: MotivoSinMedir?) -> String? {
        switch motivo {
        case .ausente: TextosZona02c.t("modelo.encendido.sin-pesos")
        case .sinRespuesta: TextosZona02c.t("modelo.encendido.sin-disco")
        case .sinRuta, .estructural, nil: nil
        }
    }

    /// Lo que se escribe junto a los botones. Con el modelo en marcha solo hace falta explicar por qué
    /// «Parar» y «Reiniciar» están apagados o por qué no los hay.
    func nota(cargado: Bool, bloqueada: Bool, servicio: Bool = false) -> String? {
        guard cargado else { return motivo }
        if servicio { return Self.servicio }
        return bloqueada ? TextosZona02c.t("modelo.encendido.lote") : nil
    }

    /// Un servicio de búsqueda o de clasificación: Brida no lo carga ni lo para.
    static var servicio: String { FormatoNumeros.textoCatalogo("barra.servicios.ayuda") }

    /// Un modelo con motor habitual se enciende al usarlo; los demás dicen con qué se ejecutan o qué les falta.
    static func sinCargaManual(_ ejecucion: ModeloEjecutable?) -> String {
        guard let ejecucion, ejecucion.estado != .motorHabitual || ejecucion.motivo != nil else { return TextosZona02c.t("modelo.encendido.solo") }
        return PresentacionEjecucion.motivo(ejecucion) ?? PresentacionEjecucion.titular(ejecucion)
    }
}

extension PestanaBenchmark {
    /// Dónde se mide la velocidad de un modelo; nil si Brida no sabe medirla o faltan sus pesos. Las pruebas
    /// cargan el modelo con su motor habitual: uno que se ejecuta de otra forma no se puede medir ahí.
    static func paraMedir(_ fila: FilaModelo, clave: String?, sinMedir: MotivoSinMedir? = nil) -> PestanaBenchmark? {
        guard EncendidoModelo.sinPesos(sinMedir) == nil else { return nil }
        guard fila.ejecucion.map({ $0.estado == .motorHabitual }) ?? true else { return nil }
        return para(clave: clave)
    }
}

/// Tarjeta de un modelo del Inventario. El alto lo iguala la rejilla. Arriba va quién es, que puede ocupar una
/// o dos líneas; abajo, sus medidas, su pie y sus botones, que miden lo mismo en todas. Lo que sobra queda entre
/// los dos bloques, así que las medidas de una fila se alinean sin reservar renglones vacíos.
struct TarjetaModelo: View {
    let fila: FilaModelo
    /// Modalidad principal declarada por el backend; nunca deducida del nombre.
    var claveModalidad: String?
    /// Todas las modalidades, con lo que además ve o genera: «Texto · Imagen».
    var modalidades: String?
    var memoriaTotalGib: Double?
    var maximoTokS: Double?
    var elegida = false
    var densidad: DensidadVistaBrida = .comoda
    /// Le faltan medidas: dice para qué sirve y mide lo que ocupa lo que se sabe, sin huecos reservados.
    var escueta = false
    /// Estado vivo de la carga: lo publica el backend y lo refresca el Inventario.
    var estadoCarga: EstadoCargaModelo = .parado
    /// Veredicto de memoria de este modelo y lo que se dice junto a los botones.
    var encendido = EncendidoModelo()
    var capacidad: ModeloCapacidad?
    /// Hora de la lectura de la que sale la memoria en uso.
    var medida: Date?
    /// Un lote del Inventario ocupa la gestión y la carga. La tarjeta no puede
    /// ofrecer acciones que el cerrojo va a ignorar.
    var bloqueada = false
    let abrir: () -> Void
    /// Cargar/Parar/Reiniciar desde la propia tarjeta; la confirmación vive en el Inventario.
    var accion: (OperacionModelo) -> Void = { _ in }
    /// Abre el benchmark de su modalidad; nil si Brida no puede medirla.
    var medirVelocidad: (() -> Void)?
    var reintentarCapacidad: () -> Void = {}
    /// Lo que resuelve por qué no se puede usar, con un clic: descargarlo o instalar lo que le falta.
    var arreglo: (titulo: String, accion: () -> Void)?
    /// Lo que ocupa en disco y lo que le falta; nil mientras se mide.
    var disco: ModeloInventarioGestion?
    /// Foco de la rejilla que contiene la tarjeta (lo inyecta el Inventario).
    @Environment(\.focoVisualFilasBrida) private var focoVisualFilas
    /// Escape en la tarjeta enfocada: cierra la ficha y deja el foco en la rejilla.
    var volver: () -> Void = {}
    /// Flechas: mueve el foco por la rejilla según sus columnas.
    var moverFoco: (DireccionNavegacionFilas) -> Bool = { _ in false }

    private var aire: CGFloat { densidad.aire }
    private var cargado: Bool { estadoCarga.estaCargado }

    var body: some View {
        contenido
            .accessibilityIdentifier("tarjeta-modelo")
    }

    private var contenido: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Button(action: abrir) {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    identidad
                    if escueta, let claveModalidad {
                        Text(ParaQueSirve.frase(fila, modalidad: claveModalidad))
                            .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if memoria != nil || rendimiento.origen != .sinDato {
                        ReglaBrida()
                        medidores
                    }
                    pie
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(FocoBotonVisualFilaBrida(visual: focoVisualFilas,
                                                fila: fila.id, abrir: abrir,
                                                volver: volver, mover: moverFoco))
            .accessibilityLabel(etiquetaAccesible)
            .accessibilityAddTraits(elegida ? [.isSelected] : [])
            .accessibilityIdentifier("fila-inventario")
            acciones
        }
        .margenCaja(aire)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if elegida { Estilo.forma(.panel).fill(Estilo.rellenoHover).padding(.horizontal, -Estilo.vueloMarca) }
        }
        .cajaBrida()
        .tooltipBrida("\(fila.modelo.nombreVisible) · \(fila.tokFuente)")
    }

    // MARK: Acciones (cargar, parar y reiniciar desde la tarjeta)

    private var acciones: some View {
        // El estado comparte fila con los botones mientras le quede un ancho en el que se lea.
        ViewThatFits(in: .horizontal) {
            ZStack(alignment: .trailing) {
                // Dos renglones de nota, sin dibujar: la fila mide lo mismo con nota o sin ella, en cualquier letra e idioma.
                Text(verbatim: Array(repeating: TextosZona02c.t("modelo.velocidad"), count: 2).joined(separator: "\n"))
                    .font(Estilo.procedencia).fixedSize().hidden().accessibilityHidden(true)
                HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                    // El ancho ideal es el mínimo: con el de la frase entera, la fila nunca cabría.
                    estadoEncendido.frame(minWidth: 132, idealWidth: 132, maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Estilo.espacioControl) { botones }.fixedSize()
                }
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .trailing)
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                estadoEncendido
                // En una tarjeta estrecha los botones que no caben juntos van uno debajo de otro, con su texto entero.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Estilo.espacioControl) { botones }
                    VStack(alignment: .trailing, spacing: Estilo.espacioControl) { botones }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private var botones: some View {
        if rendimiento.origen == .sinDato, let medirVelocidad {
            Button(TextosZona02c.t("modelo.medir-velocidad"), action: medirVelocidad)
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                .accessibilityLabel(TextosZona02c.t("modelo.medir-velocidad-de", fila.modelo.nombreVisible))
        }
        if let arreglo {
            let titular = fila.modelo.nombreVisible
            Button(arreglo.titulo, action: arreglo.accion)
                .buttonStyle(EstiloBotonBrida(tipo: .primario, alto: 24))
                .accessibilityLabel("\(arreglo.titulo): \(titular)")
        }
        if fila.cargaManual, !estadoCarga.enCurso { botonesCarga }
    }

    /// Qué pasa con el encendido, siempre escrito: el trabajo en curso, el fallo o por qué no se puede.
    @ViewBuilder
    private var estadoEncendido: some View {
        if estadoCarga.enCurso {
            Text(TextosZona02c.t("modelo.estado-con-puntos", TextosZona02c.etiquetaCarga(estadoCarga)))
                .font(Estilo.procedencia).foregroundStyle(Estilo.estadoTrabajando)
                .accessibilityLabel(TextosZona02c.t("modelo.accesible-con-estado", etiquetaAccesible, TextosZona02c.etiquetaCarga(estadoCarga)))
        } else if let motivo = estadoCarga.motivoError {
            Text(motivo)
                .font(Estilo.procedencia).foregroundStyle(Estilo.estadoError)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(TextosZona02c.t("modelo.error-al-cargar", fila.modelo.nombreVisible, motivo))
        } else if let motivo = encendido.nota(cargado: cargado, bloqueada: bloqueada && fila.cargaManual,
                                                   servicio: fila.esServicioEnMarcha) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(motivo)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(2...)
                    .fixedSize(horizontal: false, vertical: true)
                if !cargado, encendido.reintentable {
                    Button(TextosZona02c.t("comun.reintentar"), action: reintentarCapacidad)
                        .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                }
            }
        }
    }

    @ViewBuilder
    private var botonesCarga: some View {
        if cargado {
            Button(TextosZona02c.t("modelo.reiniciar")) { accion(.reiniciar) }
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                .disabled(bloqueada)
                .accessibilityLabel(EtiquetasAccionesModelo.reiniciar(fila.modelo.nombreVisible))
            Button(TextosZona02c.t("modelo.parar")) { accion(.liberar) }
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                .disabled(bloqueada)
                .accessibilityLabel(EtiquetasAccionesModelo.liberar(fila.modelo.nombreVisible))
        } else {
            Button(encendido.titulo(TextosZona02c.t("modelo.cargar"))) { accion(.cargar) }
                .buttonStyle(EstiloBotonBrida(tipo: .primario, alto: 24))
                .disabled(!encendido.puedeCargar || bloqueada)
                .accessibilityLabel(EtiquetasAccionesModelo.cargar(fila.modelo.nombreVisible, apagando: encendido.apaga))
        }
    }

    // MARK: Identidad

    /// Nombre de la tarjeta con el alias de la persona, si lo ha puesto.
    private var nombreConAlias: NombreVisible {
        AlmacenAliasModelos.compartido.aplicar(NombreModelo.visible(fila.modelo.nombre), a: fila.modelo.idBackend)
    }

    private var identidad: some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            IconoModelo(id: fila.modelo.id, tamano: densidad.ladoIcono, nombre: fila.modelo.nombre)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                // El estado solo comparte renglón con el nombre: lo de debajo tiene para sí todo el ancho.
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    Text(nombreConAlias.recortado(maximo: 40))
                        .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .tooltipBrida(nombreConAlias.completo)
                    ChipEstadoModelo(fila: fila).fixedSize()
                }
                // Qué hace y con qué motor, en un renglón si cabe.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) { modalidadYMotor(lineas: 1) }
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) { modalidadYMotor(lineas: 2) }
                }
                InsigniasModeloVista(insignias: InsigniasModelo.desde(id: fila.modelo.id, nombre: fila.modelo.nombre)
                    .sinRepetir(nombreConAlias.completo))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func modalidadYMotor(lineas: Int) -> some View {
        if claveModalidad != nil { InsigniaModalidad(clave: claveModalidad, completo: modalidades, lineas: lineas) }
        if densidad == .comoda, let motor = PresentacionEvento.motorPresentado(fila.modelo.motor) {
            Text(motor)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
                .tooltipBrida(motor)
        }
    }

    // MARK: Medidores

    /// Memoria real si el modelo está cargado y, si no, la prevista que publica el
    /// backend (`capacidad` o la puerta del Estudio). Nunca se estima en la vista.
    private var memoria: Double? { fila.memoriaVisibleGib }

    /// La misma regla que Inicio y la ficha. La barra solo compara benchmarks en tok/s.
    private var rendimiento: PresentacionRendimiento { PresentacionRendimiento.de(fila) }
    private var velocidadFraccion: Double? {
        fila.rendimientoPublicado == nil
            ? PresentacionTarjetaModelo.fraccionVelocidad(tokS: fila.tokS, maximo: maximoTokS)
            : nil
    }

    /// La memoria prevista supera la RAM del equipo: se avisa, no se oculta la cifra.
    private var excedeMemoria: Bool {
        guard let memoria, let memoriaTotalGib, memoriaTotalGib > 0 else { return false }
        return memoria > memoriaTotalGib
    }

    /// De dónde sale la cifra, cómo conseguirla si falta o que no cabe en el equipo.
    private var avisoMemoria: String? {
        guard excedeMemoria, let memoriaTotalGib else {
            return PresentacionTarjetaModelo.procedenciaMemoria(fila, capacidad: capacidad, medida: medida)
        }
        return TextosZona02c.t("modelo.no-cabe", FormatoNumeros.gib(memoriaTotalGib))
    }

    /// Solo lo que se sabe: una cifra que falta no ayuda a decidir, y «Medir velocidad» ya está en las acciones.
    private var medidores: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) { medidas }
    }

    @ViewBuilder
    private var medidas: some View {
        if memoria != nil {
            medidor(
                TextosZona02c.t(fila.modelo.ramGib == nil ? "modelo.memoria-prevista" : "modelo.memoria-en-uso"),
                texto: PresentacionTarjetaModelo.textoMemoria(
                    ramGib: memoria, totalGib: memoriaTotalGib),
                fraccion: PresentacionTarjetaModelo.fraccionMemoria(
                    ramGib: memoria, totalGib: memoriaTotalGib),
                tinte: Estilo.acento,
                aviso: avisoMemoria, avisoError: excedeMemoria)
        }
        if rendimiento.origen != .sinDato {
            medidor(
                TextosZona02c.t("modelo.velocidad"),
                texto: rendimiento.principal,
                fraccion: velocidadFraccion,
                tinte: Estilo.iconoTerciario,
                aviso: rendimiento.procedencia)
        }
    }

    private func cifra(_ texto: String, de titulo: String) -> some View {
        Text(texto)
            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
            .monospacedDigit().lineLimit(1)
            .minimumScaleFactor(0.92)
            // Solo encoge por ancho: si una fila anda justa de alto, la cifra no paga y las tarjetas siguen alineadas.
            .fixedSize(horizontal: false, vertical: true)
            .tooltipBrida(TextosZona02c.t("modelo.tooltip-valor", titulo, texto))
    }

    /// Debajo de cada cifra va su procedencia.
    private func medidor(_ titulo: String, texto: String, fraccion: Double?,
                         tinte: Color, aviso: String? = nil, avisoError: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            // Si no caben juntos, la cifra baja debajo de su nombre: ninguno de los dos se corta.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(titulo)
                    Spacer(minLength: Estilo.espacioMicro)
                    cifra(texto, de: titulo)
                }
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    EtiquetaBrida(titulo)
                    cifra(texto, de: titulo)
                }
            }
            BarraCapacidad(fraccion: fraccion ?? 0, tinte: tinte, altura: 4)
                .opacity(fraccion == nil ? 0 : 1)
                .accessibilityHidden(fraccion == nil)
            Text(aviso ?? " ")
                .font(Estilo.procedencia)
                .foregroundStyle(avisoError ? Estilo.estadoError : Estilo.textoSecundario)
                .lineLimit(1)
                .tooltipBrida(aviso)
                .opacity(aviso == nil ? 0 : 1)
                .accessibilityHidden(aviso == nil)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02c.t("modelo.tooltip-valor", titulo, texto))
    }

    // MARK: Pie

    private var pie: some View {
        let contexto = fila.modelo.contextoVisible.map { TextosZona02c.t("modelo.contexto", $0) } ?? ""
        return VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(contexto)
                    .lineLimit(1)
                    .tooltipBrida(contexto)
                Spacer(minLength: Estilo.espacioMicro)
                if let textoDisco {
                    Text(textoDisco).monospacedDigit().lineLimit(1)
                }
            }
            if let piezasQueFaltan {
                Text(piezasQueFaltan).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
    }

    private var textoDisco: String? { PresentacionTarjetaModelo.disco(disco) }
    private var piezasQueFaltan: String? { PresentacionTarjetaModelo.piezasQueFaltan(disco) }

    private var etiquetaAccesible: String {
        [
            fila.modelo.nombreVisible,
            claveModalidad == nil ? nil : InsigniaModalidad(clave: claveModalidad, completo: modalidades).textoAccesible,
            fila.modelo.memoriaEnReposo?.frase() ?? memoria.map {
                TextosZona02c.t(fila.modelo.ramGib == nil ? "modelo.accesible-memoria" : "modelo.accesible-memoria-en-uso",
                                PresentacionTarjetaModelo.textoMemoria(ramGib: $0, totalGib: memoriaTotalGib))
            },
            rendimiento.origen == .sinDato ? nil : TextosZona02c.t(
                "modelo.accesible-velocidad", [rendimiento.principal, rendimiento.procedencia].compactMap { $0 }.joined(separator: ", ")),
            textoDisco,
            piezasQueFaltan,
            TextosZona02c.etiquetaCarga(estadoCarga, servicio: fila.esServicioEnMarcha),
        ].compactMap { $0 }.joined(separator: ", ")
    }
}
