//
//  MatrizEstados.swift — inventario verificable de estados
//
//  Una celda es una sección o una pestaña con contenido propio. Cada celda
//  declara los estados exigidos (normal, carga, vacío, error y obsoleto) con
//  los componentes comunes: `EsqueletosBrida`, `ErrorLegible` (a través de
//  `EstadoSinDatos`) y la ilustración pixel de su sección con texto y acción.
//  Los argumentos de captura permiten forzarlos sin consultar el backend.
//
//  No sustituye a las vistas reales: solo interviene cuando se pide una fase
//  con `--estado=` o `--semilla=<celda>:<estado>`; sin esos argumentos Brida
//  se comporta exactamente como antes.
//

import GestorModelosCore
import SwiftUI

/// Estados fotografiables de una celda. `normal` deja la vista real; el resto
/// se dibuja con los componentes comunes. `obsoleto` conserva el aviso.
enum EstadoMatriz: String, CaseIterable, Sendable {
    case normal
    case cargando
    case vacio
    case error
    case obsoleto

    var rotulo: String {
        switch self {
        case .normal: TextosZona02d.t("matriz.normal")
        case .cargando: TextosZona02d.t("matriz.carga")
        case .vacio: TextosZona02d.t("matriz.vacio")
        case .error: TextosZona02d.t("matriz.error")
        case .obsoleto: TextosZona02d.t("matriz.obsoleto")
        }
    }
}

/// Anchos de la puerta visual. El script de capturas los recorre con `ANCHOS`;
/// aquí quedan como inventario verificable de la matriz.
enum AnchoMatriz: Int, CaseIterable, Sendable {
    case compacto = 900
    case medio = 1200
    case amplio = 1440
}

enum TipoCelda: String, Sendable {
    case seccion
    case pestanaEstudio
    /// Pestañas de la sección Galería.
    case pestanaGaleria
}

/// Fila de la matriz sección × estado. Todo lo que necesita la captura y las
/// pruebas queda en una sola estructura, sin leer archivos ni red.
struct CeldaMatriz: Equatable, Sendable {
    let id: String
    /// Título fijo al construir la lista; el visible (`titulo`) se resuelve al leerlo.
    let tituloBase: String
    let tipo: TipoCelda
    let seccionId: String
    let icono: IconoBrida
    let forma: FormaEsqueleto
    let textoVacioBase: String
    let accionVacia: String
    let causaError: String
    /// Argumento de captura que siembra contenido real sin volver a consultar
    /// el backend. `nil` cuando la celda solo muestra lo que el backend lee.
    let semilla: String?
    /// `false` mientras la pestaña pertenezca a una sección todavía no cableada.
    let implementada: Bool
    /// Valor de `--estudio=` o `--galeria=` que selecciona esta pestaña.
    let seleccion: String?

    init(id: String, titulo: String, tipo: TipoCelda, seccionId: String, icono: IconoBrida,
         forma: FormaEsqueleto, textoVacio: String, accionVacia: String, causaError: String,
         semilla: String?, implementada: Bool, seleccion: String?) {
        self.id = id
        self.tituloBase = titulo
        self.tipo = tipo
        self.seccionId = seccionId
        self.icono = icono
        self.forma = forma
        self.textoVacioBase = textoVacio
        self.accionVacia = accionVacia
        self.causaError = causaError
        self.semilla = semilla
        self.implementada = implementada
        self.seleccion = seleccion
    }

    /// El título de la sección de almacenamiento lleva el nombre vigente del troncal.
    var titulo: String {
        guard tipo == .seccion else { return tituloBase }
        return Seccion.todasPorId[seccionId]?.titulo ?? tituloBase
    }

    /// El vacío de las pestañas de Galería nombra el almacenamiento vigente.
    var textoVacio: String {
        guard tipo == .pestanaGaleria, let seleccion,
              let pestana = PestanaGaleria(rawValue: seleccion) else { return textoVacioBase }
        return MatrizEstados.textoVacio(pestana)
    }

    /// Título específico del vacío principal. Las pestañas conservan su
    /// título de estado propio cuando no existe un texto de sección.
    var tituloVacio: String? {
        guard tipo == .seccion else { return nil }
        return Seccion.todasPorId[seccionId]?.vacioTitulo
    }

    /// Ayuda del vacío: la causa real del catálogo guiado o el texto de la celda.
    var causaVacia: String {
        TextosVacioSeccion.paraSeccion(seccionId)?.causa ?? textoVacio
    }

    /// Rótulo de la acción real del vacío. `sinAccion` usa la salida forzada de
    /// la matriz (el campo de consulta no forma parte del placeholder).
    var accionVaciaEfectiva: String? {
        TextosVacioSeccion.paraSeccion(seccionId)?.accion
            ?? AccionVacioSeccion.paraCelda(self)?.rotulo
            ?? (accionVacia.isEmpty ? nil : accionVacia)
    }

    /// Icono propio del vacío: el del catálogo guiado o el de la celda.
    var iconoVacio: IconoBrida {
        TextosVacioSeccion.paraSeccion(seccionId)?.icono ?? icono
    }

    /// Detalle técnico seguro de un error forzado: se pliega bajo «Más detalles»
    /// y no incluye rutas de usuario, tokens ni claves.
    var detalleError: String {
        TextosZona02d.t("matriz.captura-forzada-el-servicio-local-no")
    }
}

enum MatrizEstados {
    /// Todas las secciones de `Seccion.todas`, en el orden de la barra lateral.
    static let secciones: [CeldaMatriz] = Seccion.todas.map { seccion in
        CeldaMatriz(
            id: seccion.id,
            titulo: seccion.titulo,
            tipo: .seccion,
            seccionId: seccion.id,
            icono: IconoBrida.seccion(seccion.id),
            forma: FormaEsqueleto.deSeccion(seccion.id),
            textoVacio: seccion.vacioDescripcion,
            accionVacia: AccionVacioSeccion.paraSeccion(seccion.id)?.rotulo ?? "",
            causaError: CausaErrorMatriz.seccion(seccion.id),
            semilla: semillas[seccion.id],
            implementada: true,
            seleccion: nil)
    }

    /// Pestañas de modalidad del Estudio (`PestanasModalidadEstudio`).
    static var pestanasEstudio: [CeldaMatriz] {
        ModalidadEstudio.allCases.map { modalidad in
            CeldaMatriz(
                id: "estudio-\(modalidad.rawValue)",
                titulo: TextosZona02d.t("matriz.estudio", modalidad == .sfx ? Self.efectosCorto : modalidad.titulo),
                tipo: .pestanaEstudio,
                seccionId: "estudio",
                icono: modalidad.icono,
                forma: .formulario,
                textoVacio: modalidad.descripcion,
                accionVacia: TextosZona02d.t("estudio.musica.ver-motores"),
                causaError: TextosZona02d.t("matriz.no-se-pudo-preparar-en-el", "\(modalidad.titulo.lowercased())"),
                semilla: "--estudio=\(Self.escenario(modalidad))",
                implementada: true,
                seleccion: Self.escenario(modalidad))
        }
    }

    /// Pestañas reales de la Galería: cinco tipos de generación y la Papelera.
    /// El vacío, el error y la carga usan los componentes comunes.
    static var pestanasGaleria: [CeldaMatriz] {
        PestanaGaleria.allCases.map { pestana in
            CeldaMatriz(
                id: "galeria-\(pestana.rawValue)",
                titulo: TextosZona02d.t("matriz.galeria", pestana == .sfx ? Self.efectosCorto : pestana.titulo),
                tipo: .pestanaGaleria,
                seccionId: "galeria",
                icono: pestana.icono,
                forma: .galeriaRejilla,
                textoVacio: Self.textoVacio(pestana),
                accionVacia: pestana.esPapelera ? TextosZona02d.t("matriz.ver-generaciones") : TextosZona02d.t("matriz.abrir-estudio"),
                causaError: TextosZona02d.t("matriz.no-se-pudo-leer-la-galeria", "\(pestana.titulo.lowercased())"),
                semilla: "--galeria=\(pestana.rawValue)",
                implementada: true,
                seleccion: pestana.rawValue)
        }
    }

    static let todas: [CeldaMatriz] = secciones + pestanasEstudio + pestanasGaleria

    static func celda(_ id: String) -> CeldaMatriz? { todas.first { $0.id == id } }

    /// Escenario de captura de cada modalidad: es el nombre que entiende
    /// `AlmacenEstudio.prepararCaptura` y admite el script de capturas.
    private static func escenario(_ modalidad: ModalidadEstudio) -> String {
        switch modalidad {
        case .imagen: "txt2img"
        case .video: "video"
        case .voz: "voz"
        case .musica: "musica"
        case .audio: "audio"
        case .texto: "texto"
        case .sfx: "sfx"
        case .tresD: "3d"
        }
    }

    /// «Efectos de sonido» no cabe en las tres palabras de un título de celda.
    private static var efectosCorto: String { TextosZona02b.texto("zona02b.galeriasfx.corto") }

    static func textoVacio(_ pestana: PestanaGaleria) -> String {
        if pestana.esPapelera {
            return TextosZona02d.t("matriz.lo-que-borres-aparecera-aqui-hasta")
        }
        if pestana == .sfx {
            return TextosZona02b.texto("zona02b.galeriasfx.singuardar", [NombreAlmacenamiento.actual.en])
        }
        return TextosZona02d.t("matriz.todavia-no-hay-guardadas", "\(pestana.titulo.lowercased())", "\(NombreAlmacenamiento.actual.en)")
    }

    /// Semillas ya existentes, confirmadas en el código de capturas.
    private static let semillas: [String: String] = [
        "inventario": "--volumen=inventario",
        "actividad": "--historial=lleno",
        "motores": "--benchmark=historial",
        "civitai": "--consulta-civitai=qwen",
        "estudio": "--estudio=txt2img",
    ]
}

/// Lectura pura de los argumentos de captura. No toca `CommandLine` salvo en
/// el valor por defecto, así que es totalmente comprobable en las pruebas.
enum ArgumentosMatriz {
    /// Fase pedida para una celda, o `nil` si la celda no es la fotografiada.
    static func estado(
        for celda: CeldaMatriz,
        en argumentos: [String] = CommandLine.arguments
    ) -> EstadoMatriz? {
        if let semilla = ArgumentosCaptura.valor("semilla", en: argumentos) {
            let partes = semilla.split(separator: ":", maxSplits: 1).map(String.init)
            if partes.count == 2, partes[0] == celda.id,
               let estado = EstadoMatriz(rawValue: partes[1].lowercased()) {
                return estado
            }
        }
        guard ArgumentosCaptura.valor("seccion", en: argumentos) == celda.seccionId,
              let texto = ArgumentosCaptura.valor("estado", en: argumentos),
              let estado = EstadoMatriz(rawValue: texto.lowercased()) else { return nil }
        // Con el Estudio o la Galería abiertos, la fase la elige la pestaña,
        // no toda la sección.
        if celda.tipo == .seccion && celda.seccionId == "estudio",
           ArgumentosCaptura.valor("estudio", en: argumentos) != nil {
            return nil
        }
        if celda.tipo == .seccion && celda.seccionId == "galeria",
           ArgumentosCaptura.valor("galeria", en: argumentos) != nil {
            return nil
        }
        if celda.tipo == .pestanaEstudio {
            guard ArgumentosCaptura.valor("estudio", en: argumentos) == celda.seleccion else { return nil }
        }
        if celda.tipo == .pestanaGaleria {
            guard ArgumentosCaptura.valor("galeria", en: argumentos) == celda.seleccion else { return nil }
        }
        return estado
    }

    /// Traducción a la fase que ya usan los almacenes. El diagnosticador sigue
    /// siendo `ErrorLegible`, aquí solo se elige el valor de la fase.
    static func fase(
        real: FaseSeccion,
        celda: CeldaMatriz,
        en argumentos: [String] = CommandLine.arguments
    ) -> FaseSeccion {
        guard let estado = estado(for: celda, en: argumentos), estado != .normal else { return real }
        switch estado {
        case .normal: return real
        case .cargando: return .cargando
        case .vacio: return .vacio
        case .error: return .error(celda.causaError)
        case .obsoleto: return .obsoleto
        }
    }

    /// Argumentos exactos que debe pasar el guion de capturas.
    static func argumentos(para celda: CeldaMatriz, estado: EstadoMatriz) -> [String] {
        var resultado = ["--seccion=\(celda.seccionId)"]
        switch celda.tipo {
        case .seccion: break
        case .pestanaEstudio:
            if let seleccion = celda.seleccion { resultado.append("--estudio=\(seleccion)") }
        case .pestanaGaleria:
            if let seleccion = celda.seleccion { resultado.append("--galeria=\(seleccion)") }
        }
        resultado.append("--estado=\(estado.rawValue)")
        return resultado
    }

    /// Identificador lógico de una referencia (celda, ancho y estado). El
    /// nombre físico del PNG lo decide el script de capturas con su convención.
    static func identificadorReferencia(
        celda: CeldaMatriz, estado: EstadoMatriz, ancho: AnchoMatriz
    ) -> String {
        "\(celda.id)-\(ancho.rawValue)-\(estado.rawValue)"
    }

    /// Total de referencias de la matriz: celdas × estados × anchos.
    static func totalReferencias() -> Int {
        MatrizEstados.todas.count * EstadoMatriz.allCases.count * AnchoMatriz.allCases.count
    }
}

/// Seam único: interviene solo si hay un argumento de captura para esta celda.
struct ForzarEstado: ViewModifier {
    let celda: CeldaMatriz

    func body(content: Content) -> some View {
        if let estado = ArgumentosMatriz.estado(for: celda), estado != .normal {
            if estado == .obsoleto {
                // Obsoleto: el banner encima y los datos atenuados debajo, en el mismo contenedor
                // (sin ContenedorSeccion anidado, que dejaba el hueco).
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    // La galería aplica su propio margen dentro del contenido: el banner lo iguala para alinearse con la rejilla.
                    VistaEstado.bannerObsoleto()
                        .padding(.horizontal, celda.seccionId == "galeria" ? Estilo.espacioMargen : 0)
                    content
                        .opacity(AtenuacionObsoleta.opacidad)
                        .saturation(AtenuacionObsoleta.saturacion)
                        .disabled(true)
                }
            } else {
                VistaEstado(celda: celda, estado: estado)
            }
        } else {
            content
        }
    }
}

extension View {
    func estadoS76(_ celda: CeldaMatriz) -> some View {
        modifier(ForzarEstado(celda: celda))
    }
}

/// Causa concreta del error forzado por tipo de sección: lo que falló, sin repetir el título.
enum CausaErrorMatriz {
    static func seccion(_ id: String) -> String {
        switch id {
        case "favoritos": return TextosZona02d.t("matriz.error-favoritos-tiempo")
        case "civitai", "hf", "descargas": return TextosZona02d.t("matriz.error-red-tiempo")
        default: return TextosZona02d.t("matriz.el-servicio-local-no-respondio-en")
        }
    }
}
