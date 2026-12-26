import GestorModelosCore
import SwiftUI

struct RelacionesPublicadasDescripcion: Sendable, Equatable {
    /// Un modelo muy usado tiene decenas de derivados: la ficha enseña los primeros y remite al resto.
    static let maximoDerivadosVisibles = 6

    let bases: [String]
    let derivados: [DerivadoHF]

    /// Los instalados van primero (son los que sirven a este modelo) y el resto conserva el orden del catálogo.
    func derivadosVisibles(instalado: (DerivadoHF) -> Bool) -> (visibles: [DerivadoHF], ocultos: Int) {
        let ordenados = derivados.filter(instalado) + derivados.filter { !instalado($0) }
        return (Array(ordenados.prefix(Self.maximoDerivadosVisibles)),
                max(0, ordenados.count - Self.maximoDerivadosVisibles))
    }
}

/// Publica los datos de la ficha antes de iniciar la generación, que puede fallar
/// por conectividad o porque el CLI instalado aún no conoce esta operación.
@MainActor
enum FlujoDescripcionModelo {
    static func generar<Resultado>(
        relaciones: RelacionesPublicadasDescripcion,
        alPublicar: (RelacionesPublicadasDescripcion) -> Void,
        generar: () async throws -> Resultado
    ) async throws -> Resultado {
        alPublicar(relaciones)
        return try await generar()
    }
}

/// Lo que la vista toma de la ficha de origen para armar la tarjeta que viaja al backend.
struct FichaOrigenDescripcion: Sendable, Equatable {
    let modelCardMarkdown: String?
    let descripcionCivitai: String?
    let arquitectura: String?
    let uso: String?
    let licencia: String?
    let baseModels: [String]
}

extension FichaOrigenDescripcion {
    init(item: ItemCatalogo) {
        modelCardMarkdown = item.modelCardMarkdown
        descripcionCivitai = item.descripcion
        arquitectura = item.ggufArchitecture ?? item.libraryName
        uso = item.tarea
        licencia = item.licenciaHf
        baseModels = item.baseModels
    }
}

/// Genera la descripción solo al mostrar la ficha; el backend conserva la caché en la carpeta de cachés del
/// volumen de modelos, nunca en el estado ni en el disco interno.
struct DescripcionModeloVista: View {
    let fila: FilaModelo
    var modelos: [FilaModelo] = []
    var alAbrirRelacion: ((ProveedorCatalogo, String, String) -> Void)?
    @State private var respuesta: RespuestaDescripcionModelo?
    @State private var error: String?
    @State private var reintento = 0
    @State private var basesPublicadas: [String] = []
    @State private var derivados: [DerivadoHF] = []
    @State private var vinculando = false
    @Environment(AlmacenApp.self) private var app: AlmacenApp?
    @Environment(AlmacenGestion.self) private var gestion: AlmacenGestion?

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            RotuloDeBloque(TextosZona02a.t("descripcion.titulo"))
            if let descripcion = respuesta?.descripcion {
                if let resumen = descripcion.resumen {
                    Text(resumen)
                        .font(Estilo.cuerpo)
                        .foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let uso = descripcion.uso {
                    FilaClaveValor(TextosZona02a.t("zona02a.descripcionmodelovistaswift.003"), uso, anchoClave: 80)
                }
                if !descripcion.puntosFuertes.isEmpty {
                    FilaClaveValor(TextosZona02a.t("zona02a.descripcionmodelovistaswift.004"), descripcion.puntosFuertes.joined(separator: " · "), anchoClave: 80)
                }
                if !descripcion.limites.isEmpty {
                    FilaClaveValor(TextosZona02a.t("zona02a.descripcionmodelovistaswift.005"), descripcion.limites.joined(separator: " · "), anchoClave: 80)
                }
                if let licencia = descripcion.licencia {
                    FilaClaveValor(TextosZona02a.t("zona02a.descripcionmodelovistaswift.001"), licencia, anchoClave: 80)
                }
                if let memoria = descripcion.memoria {
                    FilaClaveValor(TextosZona02a.t("zona02a.descripcionmodelovistaswift.002"), memoria, anchoClave: 80)
                }
                if let arquitectura = descripcion.arquitectura {
                    FilaClaveValor(TextosZona02a.t("zona02a.descripcionmodelovistaswift.006"), arquitectura, anchoClave: 80)
                }
                if repo == nil { sinFicha(sinSaberNada: descripcion.resumen == nil) }
            } else if let error {
                Text(error)
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                Button(TextosZona02a.t("comun.reintentar")) { reintento += 1 }
                    .buttonStyle(.bridaSecundario)
            } else {
                Text(TextosZona02a.t("descripcion.leyendo"))
                    .font(Estilo.ayuda)
                    .foregroundStyle(Estilo.textoSecundario)
            }
            if Self.conoceRelaciones(leida: respuesta != nil, bases: basesPublicadas, derivados: derivados) {
                ReglaBrida()
                EtiquetaBrida(TextosZona02a.t("descripcion.funciona-con")).accessibilityAddTraits(.isHeader)
                relaciones
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(fila.id)-\(reintento)-\(repo ?? "")") { await cargar() }
        .hojaBrida(isPresented: $vinculando, titulo: TextosZona02a.t("descripcion.vincular.titulo"), anchoMaximo: 480) {
            HojaVincularFicha(modelo: fila.modelo) { Task { await app?.cargarInventario() } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("descripcion.etiqueta-accesible"))
    }

    /// Sin ficha de origen: lo dice cuando de verdad no se sabe nada y siempre ofrece vincularla.
    private func sinFicha(sinSaberNada: Bool) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t(sinSaberNada ? "zona02a.descripcionmodelovistaswift.012" : "descripcion.solo-local"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Button(TextosZona02a.t("descripcion.vincular.abrir")) { vinculando = true }
                .buttonStyle(.bridaSecundario)
        }
    }

    /// Mientras se lee o si la lectura falla no se afirma que el modelo no necesite otros.
    static func conoceRelaciones(leida: Bool, bases: [String], derivados: [DerivadoHF]) -> Bool {
        leida || !bases.isEmpty || !derivados.isEmpty
    }

    private var piezas: [PiezaModelo] { respuesta?.piezas ?? [] }

    /// Lo que acompaña a los pesos: «Ve imágenes con …» y «Acelera con …», con lo que falta a la vista.
    @ViewBuilder
    private func fila(pieza: PiezaModelo) -> some View {
        let clave = TextosZona02a.t(pieza.papel == "vision" ? "descripcion.pieza.vision" : "descripcion.pieza.borrador")
        FilaClaveValor(clave, NombreModelo.visible(pieza.nombre).nombre, anchoClave: 104,
                       ausente: pieza.instalado ? nil : DatoAusente(
                           causa: TextosZona02a.t("descripcion.pieza.falta"),
                           accion: pieza.repo.map { repo in
                               (TextosZona02a.t("descripcion.descargar"), { alAbrirRelacion?(.hf, repo, repo) })
                           }))
    }

    private func instalado(_ repo: String) -> FilaModelo? { modelos.first { $0.repo == repo || $0.id == repo } }

    /// Los derivados y el original que no están aquí son otras versiones que se pueden bajar: ninguno hace falta.
    @ViewBuilder
    private var relaciones: some View {
        let recorte = RelacionesPublicadasDescripcion(bases: basesPublicadas, derivados: derivados)
            .derivadosVisibles { instalado($0.repo) != nil }
        let originales = basesPublicadas.filter { instalado($0) == nil && destinoRelacion($0) != nil }
        let otros = recorte.visibles.filter { instalado($0.repo) == nil }
        ForEach(piezas) { fila(pieza: $0) }
        if basesPublicadas.isEmpty && derivados.isEmpty && piezas.isEmpty {
            Text(TextosZona02a.t("descripcion.sin-relaciones"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        } else {
            ForEach(basesPublicadas, id: \.self) { base in
                if let instalado = instalado(base) {
                    FilaClaveValor(TextosZona02a.t("zona02a.descripcionmodelovistaswift.007"), instalado.modelo.nombreVisible, anchoClave: 104)
                } else if destinoRelacion(base) == nil {
                    FilaClaveValor(TextosZona02a.t("zona02a.descripcionmodelovistaswift.009"), base, anchoClave: 104)
                }
            }
            ForEach(recorte.visibles) { derivado in
                if let instalado = instalado(derivado.repo) {
                    FilaClaveValor(TextosZona02a.t("descripcion.depende-de-el"), instalado.modelo.nombreVisible, anchoClave: 104)
                }
            }
            if !originales.isEmpty || !otros.isEmpty {
                DesplegableBrida(TextosZona02a.t("descripcion.otras-versiones",
                                                 String(originales.count + otros.count + recorte.ocultos))) {
                    ForEach(originales, id: \.self) { base in
                        filaVersion(TextosZona02a.t("zona02a.descripcionmodelovistaswift.008", base), base, destinoRelacion(base))
                    }
                    ForEach(otros) { filaVersion($0.repo, $0.repo, (.hf, $0.repo)) }
                    if recorte.ocultos > 0 {
                        Text(TextosZona02a.t("descripcion.derivados-mas", String(recorte.ocultos)))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
            }
        }
    }

    private func filaVersion(_ texto: String, _ modelo: String,
                             _ destino: (proveedor: ProveedorCatalogo, id: String)?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(texto)
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1).truncationMode(.middle)
                .tooltipBrida(modelo)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let destino {
                BotonDescargarRelacion(modelo: modelo) { alAbrirRelacion?(destino.proveedor, destino.id, modelo) }
                    .fixedSize()
            }
        }
    }

    /// Un clic abre la ficha del modelo ausente; la descarga empieza al confirmar el plan.
    static var ayudaDescargar: String { TextosZona02a.t("zona02a.descripcionmodelovistaswift.010") }

    /// Voz que identifica el modelo de cada botón: seis filas con el mismo texto no se distinguirían.
    static func etiquetaDescargar(_ modelo: String) -> String { TextosZona02a.t("zona02a.descripcionmodelovistaswift.011", String(describing: (modelo))) }

    /// Tarjeta que se envía al backend: lo que publica la ficha de origen, con la memoria en el formato de la app.
    /// Sin ficha viajan solo las modalidades y el repositorio: el servicio lee la copia que vino con los pesos.
    static func tarjeta(fila: FilaModelo, ficha: FichaOrigenDescripcion?, repo: String? = nil) -> [String: String] {
        let modalidades = fila.modalidades + (fila.modelo.vision ? ["multimodal"] : [])
        let campos: [String: String?] = [
            "model_card_markdown": ficha?.modelCardMarkdown,
            "descripcion_civitai": ficha?.descripcionCivitai,
            "arquitectura": ficha?.arquitectura,
            "uso": ficha?.uso,
            "licencia": ficha?.licencia,
            "modalidades": modalidades.isEmpty ? nil : modalidades.joined(separator: ","),
            "repo": repo,
            "memoria": fila.memoriaVisibleGib.map(FormatoNumeros.gib),
            "base_models": ficha.flatMap { $0.baseModels.isEmpty ? nil : $0.baseModels.joined(separator: ", ") },
        ]
        return campos.compactMapValues { $0 }
    }

    private func destinoRelacion(_ texto: String) -> (proveedor: ProveedorCatalogo, id: String)? {
        if texto.hasPrefix("civitai:") { return (.civitai, String(texto.dropFirst("civitai:".count))) }
        guard texto.contains("/") else { return nil }
        return (.hf, texto)
    }

    /// Repositorio de origen: el declarado, el que la persona vinculó o el que nombra la carpeta de la caché.
    private var repo: String? {
        let declarado = fila.repo?.trimmingCharacters(in: .whitespacesAndNewlines)
        return declarado?.isEmpty == false ? declarado : FichasVinculadas.repo(deRuta: gestion?.modelo(fila.id)?.ruta)
    }

    /// La ficha publicada en Internet, o `nil` si no hay red o no existe: lo local sigue valiendo.
    private func fichaPublicada() async -> ItemCatalogo? {
        guard let repo else { return nil }
        let proveedor: ProveedorCatalogo = repo.hasPrefix("civitai:") ? .civitai : .hf
        let identificador = proveedor == .civitai ? String(repo.dropFirst("civitai:".count)) : repo
        do {
            let respuesta = try await ClienteCatalogo().explorar(
                SolicitudesCatalogo.ficha(proveedor: proveedor, id: identificador))
            return respuesta.items.first { $0.id == identificador }
        } catch {
            return nil
        }
    }

    @MainActor
    private func cargar() async {
        respuesta = nil
        error = nil
        basesPublicadas = []
        derivados = []
        let item = await fichaPublicada()
        guard !Task.isCancelled else { return }
        do {
            let resultado = try await FlujoDescripcionModelo.generar(
                relaciones: RelacionesPublicadasDescripcion(
                    bases: item?.baseModels ?? [], derivados: item?.derivadosHF ?? []),
                alPublicar: { relaciones in
                    basesPublicadas = relaciones.bases
                    derivados = relaciones.derivados
                },
                generar: {
                    try await BackendCliente().describirModelo(
                        id: fila.id, nombre: fila.modelo.nombre,
                        tarjeta: Self.tarjeta(fila: fila, ficha: item.map(FichaOrigenDescripcion.init(item:)), repo: repo))
                }
            )
            guard !Task.isCancelled else { return }
            respuesta = resultado
            if basesPublicadas.isEmpty { basesPublicadas = resultado.bases ?? [] }
        } catch is CancellationError {
            return
        } catch {
            self.error = TextosZona02a.t("zona02a.descripcionmodelovistaswift.015")
        }
    }
}

/// «Descargar…» de una relación ausente: abre la ficha del modelo y lo dice en la ayuda emergente y a VoiceOver.
private struct BotonDescargarRelacion: View {
    let modelo: String
    let accion: () -> Void

    var body: some View {
        Button(TextosZona02a.t("descripcion.descargar")) { accion() }
            .buttonStyle(.bridaSecundario)
            .tooltipBrida(DescripcionModeloVista.ayudaDescargar)
            .accessibilityLabel(DescripcionModeloVista.etiquetaDescargar(modelo))
            .accessibilityHint(DescripcionModeloVista.ayudaDescargar)
    }
}
