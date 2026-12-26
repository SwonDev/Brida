//
//  VistaMotores+Inventario.swift — lista densa del catálogo real de motores
//
//  Una fila por motor: nombre, estado, versión, modelos y mejor medida de
//  `benchmark-multimedia` con modalidad, métrica y unidad. El detalle (canal,
//  verificación, origen, integridad, benchmark) se despliega bajo la fila. Cada
//  dato conserva su procedencia: lo que el servicio no informa se lee «Sin dato».
//  El enlace de detalle solo aparece cuando hay un repositorio oficial reconocible
//  y motiva el bloqueo o el carácter experimental.
//

import GestorModelosCore
import SwiftUI

/// Se compara por lo que enseña: cada relectura del catálogo cambia su hora, y rehacer por eso todas las filas costaba 130 ms.
struct ListaMotores: View, Equatable {
    static func == (una: Self, otra: Self) -> Bool {
        una.filas == otra.filas && una.resumenCatalogo == otra.resumenCatalogo && una.nombres == otra.nombres
            && una.inventario == otra.inventario && una.actualizaciones === otra.actualizaciones
            && una.decisiones.deshaciendo == otra.decisiones.deshaciendo
            && una.decisiones.error?.decision == otra.decisiones.error?.decision
            && una.decisiones.error?.causa == otra.decisiones.error?.causa
            && (una.descubrir == nil) == (otra.descubrir == nil)
    }

    let filas: [FilaMotor]
    /// Recuento del catálogo completo («8 de 34 instalados»), aunque el filtro
    /// deje ver menos filas: el panel no debe pasar a «0 de 0».
    var resumenCatalogo: String? = nil
    /// Nombre visible por id de modelo; sin dato, se queda el id.
    var nombres: [String: String] = [:]
    /// Versión disponible, canal y autorización del motor, ya leídos.
    var actualizaciones: AlmacenActualizacionesElemento?
    /// Modelos del Inventario, para nombrar los afectados por un reinicio.
    var inventario: [FilaModelo] = []
    let preparar: (FilaMotor) -> Void
    /// Usar una versión frenada o deshacer esa decisión.
    var decisiones = AccionesVetoMotor()
    /// Pedir un plan de instalación sin descargar nada.
    var planificar: (ObjetivoAutopiloto) -> Void = { _ in }
    /// Abre el catálogo de motores y nodos nuevos, si la sección lo ofrece.
    var descubrir: (() -> Void)? = nil
    @Environment(AlmacenApp.self) private var almacen: AlmacenApp?
    /// Los motores con el detalle abierto.
    @State var abiertos: Set<String> = []
    @State private var ancho: CGFloat = 1000
    @State private var tanda = 1
    @State private var agruparPorTipo = false
    @State private var catalogoAbierto = false

    /// Las columnas secundarias aparecen progresivamente según el espacio.
    private var verVersion: Bool { Self.columnas(ancho: ancho).version }
    private var verModelos: Bool { Self.columnas(ancho: ancho).modelos }

    /// Recupera Modalidad y Versión en los mismos cortes del catálogo vigente;
    /// Modelos aparece cuando hay espacio para mantener la medida alineada.
    /// `tipo` nombra la columna Modalidad por compatibilidad con los cortes que
    /// ya usan las pruebas de adaptación.
    static func columnas(ancho: CGFloat) -> (tipo: Bool, version: Bool, modelos: Bool) {
        let ancho = ancho / Estilo.escalaLetra
        return (ancho >= 1080, ancho >= 960, ancho >= 1320)
    }

    /// En una columna estrecha, el catálogo se abre a petición para priorizar
    /// el resumen; la lista completa sigue disponible con un control visible.
    static func catalogoVisible(ancho: CGFloat, abierto: Bool) -> Bool {
        abierto || ancho / Estilo.escalaLetra >= 900
    }
    /// Ancho de la columna Estado: cabe «Actualización» con su icono en una línea.
    private static let anchoEstado: CGFloat = 196
    /// Ancho de la columna Motor: el nombre completo de los motores reales
    /// («llama.cpp (PrismML)», «LM Studio (externo)») a 1440 pt, con su icono y su chevron.
    private static let anchoMotor: CGFloat = 224
    /// Ancho de la columna Modalidad: «Búsqueda por significado» con su icono y el «+N más».
    private static let anchoModalidad: CGFloat = 216
    /// Ancho de la columna Medida: cabe «1 h, 12 min y 34 s» y, debajo, de qué es.
    private static let anchoMedida: CGFloat = 224
    /// La métrica de la celda cambia con la modalidad de la serie de
    /// `benchmark-multimedia`.
    static var rotuloEscalaMedida: String { TextosZona02d.t("motores.inventario.rotulo-escala-medida") }
    /// Anchuras de columna tal como las ve la tabla; las comprueban las pruebas.
    static var anchoColumnaMotor: CGFloat { anchoMotor }
    static var anchoColumnaEstado: CGFloat { anchoEstado }
    static var anchoColumnaModalidad: CGFloat { anchoModalidad }
    static var anchoColumnaMedida: CGFloat { anchoMedida }
    /// Lo que ocupan el chevron, el icono del motor y sus dos separaciones: el
    /// nombre dispone del resto de la columna Motor.
    static let aireColumnaMotor: CGFloat = 16 + 18 + Estilo.espacioGrupo * 2

    static var etiquetaMedida: some View {
        EtiquetaBrida(TextosZona02d.t("motores.curvas.medida"))
            .tooltipBrida(rotuloEscalaMedida)
            .accessibilityLabel(TextosZona02d.t("motores.inventario.mejor-medida-accesible"))
    }

    /// Motores y modelos pasan por el formateador único de `descargas` (`PresentacionEvento`):
    /// el motor por su nombre de presentación; el modelo, por el catálogo o su nombre visible.
    private func nombreMotor(_ id: String) -> String { PresentacionEvento.motorPresentado(id) ?? id }
    private func nombre(_ id: String) -> String { PresentacionEvento.modeloPresentado(id, nombres: nombres) }

    var body: some View {
        PanelBrida(titulo: resumen, accion: {
            HStack(spacing: Estilo.espacioControl) {
                // Menú de fila: el valor de agrupación se lee en las
                // cabeceras de grupo y en la etiqueta accesible.
                MenuAccionesBrida(TextosZona02d.t("motores.inventario.agrupar"), acciones: [
                    AccionMenuBrida(titulo: TextosZona02d.t("motores.inventario.sin-agrupar"), marcada: !agruparPorTipo) {
                        agruparPorTipo = false
                    },
                    AccionMenuBrida(titulo: TextosZona02d.t("motores.inventario.por-tipo"), marcada: agruparPorTipo) {
                        agruparPorTipo = true
                    },
                ], estiloIconoFila: true, iconoSiempreVisible: true)
                .accessibilityLabel(TextosZona02d.t("motores.inventario.agrupar-motores"))
                .accessibilityValue(agruparPorTipo ? TextosZona02d.t("motores.inventario.por-tipo") : TextosZona02d.t("motores.inventario.sin-agrupar"))
                .tooltipBrida(agruparPorTipo ? TextosZona02d.t("motores.inventario.agrupar-por-tipo") : TextosZona02d.t("motores.inventario.agrupar-sin-agrupar"))
                if let descubrir {
                    Button(TextosZona02d.t("motores.inventario.descubrir")) { descubrir() }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02d.t("motores.inventario.descubrir-accesible"))
                        .tooltipBrida(TextosZona02d.t("motores.inventario.descubrir-tooltip"))
                }
            }
        }) {
            VStack(spacing: 0) {
                if Self.catalogoVisible(ancho: ancho, abierto: catalogoAbierto) {
                    if ancho / Estilo.escalaLetra < 900 {
                        HStack {
                            Spacer()
                            Button(TextosZona02d.t("motores.inventario.ocultar-catalogo")) { catalogoAbierto = false }
                                .buttonStyle(.bridaSecundario)
                        }
                        .padding(.bottom, Estilo.espacioTarjeta)
                    }
                    if filas.isEmpty {
                        // El filtro no dejó ninguna fila: se dice y se ofrece la salida,
                        // en lugar de dejar el panel con la cabecera y nada debajo.
                        vacioFiltro
                    } else {
                        cabeceraMotores
                        if agruparPorTipo {
                            ForEach(TipoMotor.allCases, id: \.id) { tipo in
                                let grupo = filas.filter { $0.tipoB23 == tipo }
                                if !grupo.isEmpty {
                                    Self.tituloGrupo(tipo.titulo)
                                    ForEach(grupo) { fila in Self.filaDeGrupo(contenidoFila(fila)) }
                                }
                            }
                            let sinTipo = filas.filter { $0.tipoB23 == nil }
                            if !sinTipo.isEmpty {
                                Self.tituloGrupo(TextosZona02d.t("comun.sin-dato"))
                                ForEach(sinTipo) { fila in Self.filaDeGrupo(contenidoFila(fila)) }
                            }
                        } else {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ReglaBrida()
                                ForEach(filas.montadas(tanda)) { fila in
                                    contenidoFila(fila)
                                    if fila.id != filas.last?.id { ReglaBrida() }
                                }
                            }
                            .montaPorTandas($tanda, total: TandaMontaje.ultima)
                        }
                    }
                } else {
                    HStack {
                        Button(TextosZona02d.t("motores.inventario.mostrar-catalogo")) { catalogoAbierto = true }
                            .buttonStyle(.bridaSecundario)
                            .accessibilityLabel(TextosZona02d.t("motores.inventario.mostrar-catalogo-accesible"))
                        Spacer(minLength: 0)
                    }
                }
            }
            .espacioTablaBrida("motores")
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
        // Solo capturas: abre la fila cuyo respaldo histórico se ha sembrado
        // para que el campo propio sea visible sin tocar el sistema.
        .onAppear {
            if let id = ArgumentosCaptura.valor("respaldo-motor") { abiertos.insert(id) }
            // Solo capturas: en columna estrecha el catálogo se abre a petición.
            if ArgumentosCaptura.catalogoMotoresAbierto() { catalogoAbierto = true }
        }
    }

    /// Vacío del catálogo filtrado: qué falta y cómo volver a verlo todo.
    private var vacioFiltro: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            ReglaBrida()
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                IconoPixel(.vacio)
                    .foregroundStyle(Estilo.textoSecundario)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(TextosBrida.texto("motores.vacio.filtro",
                                           respaldo: "Ningún motor coincide con el filtro"))
                        .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                    Text(TextosBrida.texto("motores.vacio.filtro.ayuda",
                                           respaldo: "Quita el filtro de modalidad para ver los motores de todas."))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Estilo.espacioTarjeta)
            .accessibilityElement(children: .combine)
        }
    }

    /// Cifra del panel: «8 de 34 instalados», nunca un «8/34» sin palabra. Se
    /// dicen los dos números seguidos para que la comparación se lea de un golpe.
    private var resumen: String {
        resumenCatalogo ?? Self.resumenInstalados(instalados: Self.instalados(filas), total: Self.motoresDeBrida(filas))
    }

    /// Un programa aparte que Brida ve, como LM Studio, sale en la lista pero no es uno de sus motores.
    static func motoresDeBrida(_ filas: [FilaMotor]) -> Int { filas.count { !$0.externo } }

    static func instalados(_ filas: [FilaMotor]) -> Int {
        filas.filter { $0.instalado && !$0.externo }.count
    }

    /// Texto del recuento del catálogo. Función pura para probarlo sin la vista.
    static func resumenInstalados(instalados: Int, total: Int) -> String {
        let cifras = TextosZona02d.t("x.recuento",
                                     FormatoNumeros.entero(instalados),
                                     FormatoNumeros.entero(total))
        return TextosZona02d.t(instalados == 1 ? "motores.inventario.instalado-uno" : "motores.inventario.instalado-otros",
                               cifras)
    }

    /// Encabezado de la lista: los rótulos y sus filas leen la misma especificación.
    private var cabeceraMotores: some View {
        FilaTablaBrida(tabla: "motores", columnas: columnasMotores, esCabecera: true) { columna in
            if columna.clave == .medida {
                Self.etiquetaMedida
            } else {
                EtiquetaBrida(columna.titulo)
            }
        }
    }

    private var columnasMotores: [ColumnaTabla<ColumnaMotor>] {
        Self.columnasMotores(ancho: ancho)
    }

    /// Especificación de columnas para un ancho dado. Función pura: una prueba
    /// comprueba que a 1440 pt caben todas y que Motor no trunca.
    static func columnasMotores(ancho: CGFloat) -> [ColumnaTabla<ColumnaMotor>] {
        let visibles = columnas(ancho: ancho)
        var columnas: [ColumnaTabla<ColumnaMotor>] = [
            ColumnaTabla(.motor, TextosZona02d.t("comun.motor"), ancho: .fijo(anchoMotor))]
        if visibles.tipo {
            columnas.append(ColumnaTabla(.modalidad, TextosZona02d.t("modalidad.modalidad"), ancho: .fijo(anchoModalidad)))
        }
        columnas.append(ColumnaTabla(.estado, TextosZona02d.t("harness.columna-estado"), ancho: .fijo(anchoEstado)))
        if visibles.version {
            columnas.append(ColumnaTabla(.version, TextosZona02d.t("plan-catalogo.version"), ancho: .flexible(minimo: 80)))
        }
        // Sin versión, la medida ocupa el sobrante: la última columna llega al borde derecho.
        let medidaFlexible = !visibles.version
        columnas.append(ColumnaTabla(.medida, TextosZona02d.t("motores.curvas.medida"),
                                     ancho: medidaFlexible ? .flexible(minimo: anchoMedida) : .fijo(anchoMedida),
                                     alineacion: .fin))
        return columnas
    }

    /// Columnas del esqueleto de carga: salen de la misma especificación que pinta
    /// la tabla, así que la carga no puede mantener una lista de columnas paralela.
    static func columnasEsqueletoCarga(ancho: CGFloat) -> [ColumnaTabla<String>] {
        ColumnasEsqueleto.desde(columnasMotores(ancho: ancho))
    }

    nonisolated enum ColumnaMotor: Hashable, Sendable { case motor, modalidad, estado, version, medida }

    // MARK: Fila

    @ViewBuilder
    private func contenidoFila(_ fila: FilaMotor) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            filaMotor(fila)
            if abiertos.contains(fila.id) {
                detalle(fila)
            }
        }
    }

    private func filaMotor(_ fila: FilaMotor) -> some View {
        let abierta = abiertos.contains(fila.id)
        let columnas = columnasMotores
        return Button {
            if abierta { abiertos.remove(fila.id) } else { abiertos.insert(fila.id) }
        } label: {
            FilaTablaBrida(tabla: "motores", columnas: columnas) { columna in
                celdaMotor(fila, columna.clave, abierta: abierta).medirContenidoTabla()
            }
            .contentShape(Rectangle())
            .environment(\.identidadFilaTabla, "\(fila.id)")
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .destinoDesplazamiento("motor-\(fila.id)")
        .tooltipBrida(Self.ayudaFila(fila, nombre: nombre))
        .accessibilityLabel(Self.etiquetaAccesible(
            motor: nombreMotor(fila.id), estado: presentacion(fila).texto,
            version: fila.instalado ? fila.versionInstalada : "", medida: fila.mejorMedida?.etiquetaAccesible(historica: fila.medidaEsHistorica)))
        .accessibilityHint(abierta ? TextosZona02d.t("motores.inventario.pulsa-ocultar") : TextosZona02d.t("motores.inventario.pulsa-ver"))
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private func celdaMotor(_ fila: FilaMotor, _ clave: ColumnaMotor, abierta: Bool) -> some View {
        switch clave {
        case .motor:
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                IconoPixel(abierta ? .desplegableAbierto : .desplegableCerrado)
                    .foregroundStyle(Estilo.textoSecundario)
                    .frame(width: 16)
                IconoMotor(id: fila.id, tamano: 18)
                Text(nombreMotor(fila.id))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                    .lineLimit(1).truncationMode(.tail)
                    .tooltipBrida(fila.id)
            }
        case .modalidad:
            modalidadesCelda(fila)
        case .estado:
            estado(fila)
        case .version:
            versiones(fila)
        case .medida:
            if let medida = fila.mejorMedida {
                let pie = Self.pieMedida(fila, medida)
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
                        IconoPixel(.rendimiento)
                            .foregroundStyle(Estilo.textoSecundario)
                            .accessibilityHidden(true)
                        Text(medida.cifra)
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
                            .monospacedDigit().lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    }
                    if let pie { textoPieMedida(pie) }
                }
                .tooltipBrida(Self.ayudaMedida(fila, medida))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(medida.etiquetaAccesible(historica: fila.medidaEsHistorica))
            } else {
                Text("–")
                    .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                    .tooltipBrida(TextosZona02d.t("motores.inventario.sin-medida-tooltip"))
                    .accessibilityLabel(TextosBrida.texto("motores.medida.sin-medida", respaldo: "Sin medida"))
            }
        }
    }

    // Un motor sin instalar conserva su mejor marca, pero no pasa por la de hoy.
    private static func pieMedida(_ fila: FilaMotor, _ medida: MedidaMotor) -> String? {
        let partes = [medida.pie, fila.medidaEsHistorica
            ? TextosBrida.texto("motores.medida.historica", respaldo: "cuando estaba instalado") : nil]
            .compactMap(\.self)
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }

    private func textoPieMedida(_ pie: String) -> some View {
        Text(pie)
            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Modalidad declarada por el backend, con su icono y su nombre. Si declara
    /// varias, se nombran todas (la principal primero) y el resto queda como «+N».
    @ViewBuilder
    private func modalidadesCelda(_ fila: FilaMotor) -> some View {
        if let principal = fila.modalidadPrincipal {
            Self.modalidad(principal, resto: fila.etiquetasModalidad.count - 1)
            .tooltipBrida(Self.ayudaModalidad(fila))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(TextosZona02d.t("insignia-modalidad.modalidad-2", fila.etiquetasModalidad.joined(separator: ", ")))
        } else {
            Text(TextosBrida.texto("motores.modalidad.sin-clasificar", respaldo: "Sin clasificar"))
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
                .tooltipBrida(TextosZona02d.t("motores.inventario.sin-modalidades"))
                .accessibilityLabel(TextosBrida.texto("motores.modalidad.sin-clasificar", respaldo: "Sin clasificar"))
        }
    }

    /// La modalidad principal con su icono y cuántas más declara el motor.
    static func modalidad(_ principal: String, resto: Int) -> some View {
        HStack(spacing: Estilo.espacioMicro) {
            // Misma regla que `InsigniaModalidad`: una clave fuera de la
            // taxonomía conserva su texto y lleva el icono genérico.
            IconoPixel(ModalidadBrida.desdeClave(principal)?.icono ?? .modeloGenerico)
                .foregroundStyle(Estilo.textoSecundario)
                .accessibilityHidden(true)
            Text(PresentacionModalidad.titulo(principal))
                .font(Estilo.mono(12)).foregroundStyle(Estilo.textoCuerpo)
            if resto > 0 {
                Text("+\(resto)")
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private static func ayudaModalidad(_ fila: FilaMotor) -> String {
        let declaradas = fila.etiquetasModalidad
        guard !declaradas.isEmpty else {
            return TextosZona02d.t("motores.inventario.sin-modalidades")
        }
        return TextosZona02d.t("motores.inventario.modalidades-declaradas", "\(declaradas.joined(separator: ", "))")
    }

    private static func ayudaMedida(_ fila: FilaMotor, _ medida: MedidaMotor) -> String {
        let completa = [medida.rotulo, [medida.cifra, medida.pie].compactMap(\.self).joined(separator: " "), medida.procedencia].joined(separator: " · ")
        guard fila.medidaEsHistorica else { return completa }
        return TextosZona02d.t("motores.inventario.medida-historica-completa", "\(completa)")
    }

    /// Etiqueta de accesibilidad de la fila: nombre de presentación del motor, estado,
    /// versión instalada (o «sin dato»; vacía si no está instalado) y, si existe, la mejor medida.
    static func etiquetaAccesible(motor: String, estado: String, version: String?, medida: String?) -> String {
        ([motor, estado, version ?? TextosZona02d.t("motores.dosusuarios.version-sin-dato")] + [medida].compactMap(\.self))
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Texto completo de la fila para el tooltip: la versión y los modelos
    /// que a 900 pt se recortan con «…».
    /// Título de grupo con la sangría de la columna Motor: el `VStack` de la
    /// lista no centra los encabezados que no son filas.
    @ViewBuilder
    static func tituloGrupo(_ titulo: String) -> some View {
        // Subtítulo de grupo, no cabecera de columna: no se parece a «MOTOR» ni a «ESTADO».
        Text(titulo)
            .font(Estilo.cuerpo).foregroundStyle(Estilo.textoEnfasis)
            .padding(.leading, 16 + Estilo.espacioGrupo)
            .padding(.top, Estilo.espacioControl)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// La lista agrupada no usa `ListaBrida`: su fila es `FilaTablaBrida`, que ya pone el aire
    /// vertical de cada fila de datos; aquí solo se añade la regla, sin relleno doble.
    @ViewBuilder
    static func filaDeGrupo<Contenido: View>(_ contenido: Contenido) -> some View {
        VStack(spacing: 0) {
            contenido
                .frame(maxWidth: .infinity, alignment: .leading)
            ReglaBrida()
        }
    }

    static func ayudaFila(_ fila: FilaMotor, nombre: (String) -> String) -> String {
        var lineas = [fila.id]
        lineas.append(TextosZona02d.t("explorador.filtro-tipo", "\(fila.etiquetaTipoB23)"))
        if fila.externo {
            lineas.append(TextosZona02d.t("motores.inventario.motor-externo-ayuda"))
        }
        if let porque = fila.porque { lineas.append(porque) }
        if let mensaje = fila.mensajeExterno, !mensaje.isEmpty {
            lineas.append(mensaje)
        }
        if let instalada = fila.versionInstalada { lineas.append(TextosZona02d.t("motores.inventario.version-instalada", "\(instalada)")) }
        if fila.actualizacionDisponible, let disponible = fila.versionDisponible {
            lineas.append(TextosZona02d.t("motores.inventario.version-disponible", "\(TextoLegible.limpiar(disponible))"))
        }
        if !fila.compatibles.isEmpty {
            lineas.append(TextosZona02d.t("motores.inventario.modelos",
                                          fila.compatibles.map(nombre).joined(separator: ", ")))
        }
        return lineas.joined(separator: "\n")
    }

    private func presentacion(_ fila: FilaMotor) -> PresentacionEstadoMotor {
        fila.presentacionEstado(enMarcha: almacen?.enMarcha?.modelos.contains { $0.motor == fila.id } == true)
    }

    /// La decisión la toma `FilaMotor.presentacionEstado`; aquí solo se pinta.
    /// La palabra va siempre junto al icono y al color.
    @ViewBuilder
    private func estado(_ fila: FilaMotor) -> some View {
        let presentacion = presentacion(fila)
        if presentacion.usaInsignia {
            InsigniaBrida(presentacion.texto, tono: Self.tonoInsignia(presentacion.tono))
                .tooltipBrida(Self.ayudaEstado(fila, presentacion))
                .accessibilityLabel(TextosBrida.texto("motores.estado.etiqueta",
                                                     respaldo: "Estado: %@", causa: presentacion.texto))
        } else {
            estadoConIcono(presentacion.texto, icono: presentacion.icono,
                           color: Self.colorTono(presentacion.tono))
                .tooltipBrida(Self.ayudaEstado(fila, presentacion))
        }
    }

    private static func tonoInsignia(_ tono: TonoEstadoMotor) -> InsigniaBrida.Tono {
        switch tono {
        case .activo: .activo
        case .trabajando: .novedad
        case .error: .error
        case .neutro: .desconocido
        }
    }

    private static func colorTono(_ tono: TonoEstadoMotor) -> Color {
        switch tono {
        case .activo: Estilo.estadoActivo
        case .trabajando: Estilo.acento
        case .error: Estilo.estadoError
        case .neutro: Estilo.estadoDesconocido
        }
    }

    /// La palabra de la celda y, si hace falta, el porqué.
    static func ayudaEstado(_ fila: FilaMotor, _ presentacion: PresentacionEstadoMotor) -> String {
        [presentacion.texto, fila.porque ?? fila.textoActualizacion ?? (fila.instalado ? nil : fila.motivoNoInstalable)]
            .compactMap { $0 }.joined(separator: ". ")
    }

    /// Estado con su icono y su palabra: el icono y el color acompañan al texto.
    private func estadoConIcono(_ texto: String, icono: IconoBrida, color: Color) -> some View {
        HStack(spacing: Estilo.espacioMicro) {
            IconoPixel(icono)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(texto)
                .font(Estilo.mono(12))
                .foregroundStyle(color)
                .lineLimit(1)
                .tooltipBrida(texto)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(texto)
    }

    private func versiones(_ fila: FilaMotor) -> some View {
        let texto = fila.textoVersion
        return Text(texto ?? (!fila.instalado ? "–" : TextosZona02d.t("comun.sin-dato")))
            .font(Estilo.mono(12))
            .foregroundStyle(texto == nil ? Estilo.textoSecundario : Estilo.textoEnfasis)
            // «b12680 → b12681» no se corta a 900 pt: encoge un poco antes de truncar.
            .lineLimit(1).minimumScaleFactor(0.92).truncationMode(.middle)
            .tooltipBrida(fila.textoActualizacion ?? fila.versionInstalada)
    }

    // MARK: Detalle

    /// Una frase que se lee sin desplegar nada.
    private func avisoALaVista(_ texto: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso)
                .foregroundStyle(Estilo.estadoTrabajando)
                .accessibilityHidden(true)
            Text(texto)
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(texto)
    }

    private func detalle(_ fila: FilaMotor) -> some View {
        // Si el elemento tiene bloque de actualizaciones, esas cifras son las
        // suyas; las de `motores` se quedan para los motores que aún no lo
        // tienen.
        let conActualizaciones = actualizaciones?.elemento("motor:\(fila.id)") != nil
        return VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            // Lo accionable va primero: actualizar o instalar sin recorrer metadatos.
            seccionExterna(fila)
            bloqueActualizaciones(fila)
            // Antes del botón: quien lo instala sabe que todavía no podrá conversar con él.
            if let limite = fila.sinServidor { avisoALaVista(limite) }
            accionesInstalacion(fila)
            DesinstalarMotorVista(fila: fila, instalar: { preparar(fila) })
            FrenosMotorVista(fila: fila, acciones: decisiones)
            // MOTOR-SUSHI: si el presupuesto de memoria no llega al óptimo del modelo, se avisa aquí, sin
            // plegar: es lo primero que explica por qué el motor irá lento.
            if let aviso = fila.avisoMemoria, !aviso.isEmpty { avisoALaVista(aviso) }
            if fila.id == "comfyui" { VistaAceleracionAppleSilicon() }
            // El resto del detalle empieza plegado; la fila ya resume estado y medida.
            DivulgacionProgresivaBrida {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    FilaClaveValor(TextosZona02d.t("plan-catalogo.tipo"), fila.etiquetaTipoB23, anchoClave: 140)
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        EtiquetaBrida(TextosZona02d.t("motores.inventario.modalidades-declaradas-etiqueta"))
                        let claves = fila.modalidades.map(\.rawValue) + fila.modalidadesFueraTaxonomia
                        if claves.isEmpty {
                            Text(TextosZona02d.t("comun.sin-dato")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                        } else {
                            FlujoBrida(espacio: Estilo.espacioControl) {
                                ForEach(claves, id: \.self) { clave in
                                    InsigniaModalidad(clave: clave).fixedSize()
                                }
                            }
                        }
                    }
                    if let porque = fila.porque {
                        FilaClaveValor(TextosZona02d.t("motores.situacion.titulo"), porque, anchoClave: 140)
                    }
                    if !verVersion {
                        FilaClaveValor(TextosZona02d.t("plan-catalogo.version"), fila.textoVersion ?? TextosZona02d.t("comun.sin-dato"), anchoClave: 140)
                    }
                    if !fila.aliasB23.isEmpty {
                        FilaClaveValor(TextosZona02d.t("motores.inventario.alias-anteriores"), fila.aliasB23.joined(separator: ", "), anchoClave: 140)
                    }
                    if !fila.instalado, fila.instalable != true,
                       let causa = fila.motivoNoInstalable {
                        // Un motor que el backend no puede instalar no ofrece propuesta; se dice por qué.
                        FilaClaveValor(TextosZona02d.t("motores.inventario.no-instalable"), TextoLegible.limpiar(causa), anchoClave: 140)
                    }
                    if !conActualizaciones, let canal = fila.canal, canal != "bloqueado" {
                        FilaClaveValor(TextosZona02d.t("motores.inventario.canal"), [canal, fila.canalMotivo.map(TextoLegible.limpiar)]
                            .compactMap { $0 }.joined(separator: " · "), anchoClave: 140)
                    }
                    if let verificacion = fila.verificacion {
                        FilaClaveValor(TextosZona02d.t("motores.inventario.verificacion"), PresentacionEvento.abreviarHashes(TextoLegible.limpiar(verificacion)), anchoClave: 140)
                            .tooltipBrida(TextoLegible.limpiar(verificacion))
                    }
                    if !conActualizaciones, let comprobado = fila.comprobado {
                        FilaClaveValor(TextosZona02d.t("motores.inventario.comprobado"), FormatoNumeros.fecha(texto: comprobado), anchoClave: 140)
                    }
                    if !conActualizaciones, let instalada = fila.versionInstalada {
                        FilaClaveValor(TextosZona02d.t("motores.inventario.instalada"), instalada, anchoClave: 140)
                    }
                    if !conActualizaciones, let disponible = fila.versionDisponible {
                        FilaClaveValor(TextosZona02d.t("voz.subtipos.disponible"), TextoLegible.limpiar(disponible), anchoClave: 140)
                    }
                    if let notas = fila.notasRelease, !notas.isEmpty {
                        NotasReleaseMotorVista(texto: notas)
                    }
                    if let respaldo = fila.versionRespaldo {
                        FilaClaveValor(TextosZona02d.t("motores.inventario.respaldo"), respaldo, anchoClave: 140)
                            .tooltipBrida(TextosZona02d.t("motores.inventario.respaldo-tooltip"))
                    }
                    if let origen = fila.origen {
                        FilaClaveValor(TextosZona02d.t("motores.instalacion.origen-oficial"), origen, anchoClave: 140)
                    }
                    if let hash = fila.hash {
                        FilaClaveValor(TextosZona02d.t("motores.instalacion.integridad"), String(hash.prefix(12)) + (hash.count > 12 ? "…" : ""), anchoClave: 140)
                            .tooltipBrida(hash)
                    }
                    let modelosInstalados = fila.nombresModelosB23.isEmpty
                        ? fila.compatibles.map(nombre) : fila.nombresModelosB23
                    if !modelosInstalados.isEmpty {
                        FilaClaveValor(TextosZona02d.t("datos.modelos"), modelosInstalados.joined(separator: ", "), anchoClave: 140)
                    } else if !verModelos {
                        FilaClaveValor(TextosZona02d.t("datos.modelos"), TextosZona02d.t("comun.sin-dato"), anchoClave: 140)
                    }
                    if !fila.modelosConocidosB23.isEmpty {
                        DesplegableBrida(TextosZona02d.t("motores.inventario.conocidos-sin-instalar")) {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(fila.modelosConocidosB23, id: \.id) { modelo in
                                    Text(PresentacionEvento.nombreDeModelo(nombre: modelo.nombre, id: modelo.id))
                                        .font(Estilo.mono(11)).foregroundStyle(Estilo.textoSecundario)
                                }
                            }
                        }
                        .accessibilityLabel(TextosZona02d.t("motores.inventario.conocidos-accesible", "\(NombreModelo.presentable(fila.id))"))
                    }
                    if let medida = fila.mejorMedida {
                        FilaClaveValor(medida.rotulo, [medida.cifra, medida.pie].compactMap(\.self).joined(separator: " ")
                                       + (medida.muestra.map { " · \($0)" } ?? ""), anchoClave: 140)
                        Text(medida.procedencia)
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .padding(.leading, 140 + Estilo.espacioGrupo)
                            .fixedSize(horizontal: false, vertical: true)
                        if medida.modalidad != .generacion {
                            Text(TextosZona02d.t("motores.inventario.escala-propia", "\(medida.etiqueta.lowercased())"))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                                .padding(.leading, 140 + Estilo.espacioGrupo)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(.leading, 16 + Estilo.espacioGrupo)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Ficha del motor externo. Prioridad, carpeta real de sus modelos, aviso de
    /// disco interno y el único botón que puede abrirlo.
    @ViewBuilder
    private func seccionExterna(_ fila: FilaMotor) -> some View {
        if fila.externo {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02d.t("motores.inventario.motor-externo"))
                FilaClaveValor(
                    TextosZona02d.t("motores.inventario.prioridad"),
                    TextosZona02d.t("motores.inventario.prioridad-externa"),
                    anchoClave: 140)
                if let mensaje = fila.mensajeExterno {
                    Text(mensaje)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 140 + Estilo.espacioGrupo)
                }
                if let carpeta = fila.modelosDir {
                    FilaClaveValor(TextosZona02d.t("motores.inventario.carpeta-modelos"), carpeta, anchoClave: 140)
                        .tooltipBrida(fila.modelosEnTroncal == true
                                      ? TextosZona02d.t("motores.inventario.en-troncal")
                                      : TextosZona02d.t("motores.inventario.fuera-troncal"))
                }
                if fila.modelosEnTroncal == false, let aviso = fila.avisoAlmacenamiento {
                    HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                        IconoPixel(.informacion)
                            .foregroundStyle(Estilo.estadoTrabajando)
                            .accessibilityHidden(true)
                        Text(aviso)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 140 + Estilo.espacioGrupo)
                    .accessibilityElement(children: .combine)
                }
                if fila.puedeAbrirApp, let ruta = fila.appRuta {
                    BotonAbrirLMStudio(rutaApp: ruta, aviso: fila.avisoAbrir ?? "")
                        .padding(.leading, 140 + Estilo.espacioGrupo)
                }
            }
        }
    }

    /// Estado, canal e historial del elemento, antes que los metadatos.
    @ViewBuilder
    private func bloqueActualizaciones(_ fila: FilaMotor) -> some View {
        // Sin instalar también, si es porque su versión no se pudo poner: el motivo va en su fila.
        if !fila.externo, fila.instalado || actualizaciones?.elemento("motor:\(fila.id)")?.estado == "revertido" {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    EtiquetaBrida(TextosZona02d.t("motores.inventario.actualizaciones"))
                    Spacer(minLength: 0)
                    BotonFichaUniversal(
                        entidad: IdFichaUniversal(tipo: .motor, referencia: fila.id,
                                                  titulo: nombreMotor(fila.id)),
                        compacto: true)
                }
                if let actualizaciones, let elemento = actualizaciones.elemento("motor:\(fila.id)") {
                    VistaActualizacionElemento(elemento: elemento, almacen: actualizaciones,
                                               inventario: inventario, mostrarNombre: false,
                                               versionDetectada: fila.actualizacionDisponible
                                                   ? fila.versionDisponible : nil)
                } else {
                    HStack(spacing: Estilo.espacioControl) {
                        Text(TextosZona02d.t("motores.inventario.sin-estado-actualizacion"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        Button(TextosZona02d.t("motores.inventario.cargar-estado")) {
                            Task { await actualizaciones?.cargar(.motor) }
                        }
                        .buttonStyle(.bridaSecundario)
                        .disabled(actualizaciones == nil)
                        .accessibilityLabel(TextosZona02d.t("motores.inventario.cargar-estado-accesible", "\(NombreModelo.presentable(fila.id))"))
                    }
                }
            }
        }
    }

    /// Instalar es una acción de la fila abierta, no del pie del detalle.
    @ViewBuilder
    private func accionesInstalacion(_ fila: FilaMotor) -> some View {
        if fila.permitePropuestaInstalacion, fila.desinstalado == nil {
            HStack(spacing: Estilo.espacioControl) {
                Button(TextosZona02d.t("motores.novedades.ver-propuesta")) { preparar(fila) }
                    .buttonStyle(.bridaSecundario)
                    .deshabilitadaPorCondicion(.instalarMotor)
                    .accessibilityLabel(TextosZona02d.t("motores.novedades.ver-propuesta-de", "\(NombreModelo.presentable(fila.id))"))
                Button(TextosZona02d.t("comun.instalar")) {
                    let tipo = fila.tipoB23 == .runtimeDedicado ? "runtime_dedicado" : "motor"
                    planificar(ObjetivoAutopiloto(tipo: tipo, id: fila.id))
                }
                .buttonStyle(.bridaSecundario)
                .deshabilitadaPorCondicion(.instalarMotor)
                .tooltipBrida(TextosZona02d.t("motores.inventario.pide-plan-tooltip"))
                .accessibilityLabel(TextosZona02d.t("motores.inventario.preparar-instalacion", "\(NombreModelo.presentable(fila.id))"))
            }
            .padding(.top, Estilo.espacioMicro)
        }
    }
}
