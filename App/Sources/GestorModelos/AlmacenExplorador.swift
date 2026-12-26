//
//  AlmacenExplorador.swift — estado de los exploradores HF y Civitai
//
//  Almacén propio de los exploradores, separado del de Inicio/Inventario para
//  no tocar sus archivos. Solo lee bajo demanda: no hay sondeo ni búsqueda por
//  carácter. Toda lectura pasa por `ClienteCatalogo` sobre el runner cerrado.
//

import Foundation
import GestorModelosCore
import Observation

@Observable
@MainActor
public final class AlmacenExplorador {
    let cliente: ClienteCatalogo

    public var hf = EstadoListado()
    public var civitai = EstadoListado()
    public var enumsCivitai: EnumsCatalogo?
    /// Motivo legible si la lectura de enums de Civitai falló.
    public var errorEnums: String?
    public var ficha = EstadoFicha()
    public var plan = EstadoPlanPreparado()
    /// Lo que se ha preguntado de los favoritos, por repositorio.
    var favoritos: [String: ItemCatalogo] = [:]

    /// Generación de búsqueda por proveedor: una respuesta de una búsqueda
    /// anterior (o de su página siguiente) se descarta.
    @ObservationIgnored private var generaciones: [ProveedorCatalogo: Int] = [:]
    @ObservationIgnored var generacionVersionFicha = 0
    /// Lo que ya se sabe de cada repositorio: al volver a buscar, su fila lo dice al momento.
    @ObservationIgnored var encajes: [String: EncajeCatalogo] = [:]
    @ObservationIgnored var comprobacionEncajes: Task<Void, Never>?
    @ObservationIgnored var reintentoEncajes: Task<Void, Never>?
    @ObservationIgnored var intentosEncaje = 0
    @ObservationIgnored var esperasEncaje: [Duration] = [.seconds(20), .seconds(60)]

    public init(cliente: ClienteCatalogo = ClienteCatalogo()) {
        self.cliente = cliente
    }

    public func estado(_ proveedor: ProveedorCatalogo) -> EstadoListado {
        switch proveedor {
        case .hf: return hf
        case .civitai: return civitai
        }
    }

    /// Búsqueda explícita (botón o Return): reinicia la paginación y el cursor.
    /// `modalidades` viaja en la consulta de Civitai (filtro del backend) y se
    /// recuerda en el estado para que la página siguiente la conserve.
    public func buscar(
        proveedor: ProveedorCatalogo, consulta: String, filtros: FiltrosExplorador,
        modalidades: [String] = []
    ) async {
        let consulta = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        let generacion = (generaciones[proveedor] ?? 0) + 1
        generaciones[proveedor] = generacion
        var estado = estado(proveedor)
        // Sobre la portada guardada no se enseña un indicador: sigue a la vista hasta que llega la de ahora.
        let sobrePortada = estado.desdePortada && consulta.isEmpty && modalidades.isEmpty && estado.filtros == filtros
        estado.consulta = consulta
        estado.filtros = filtros
        if !sobrePortada {
            estado.desdePortada = false
            estado.fase = .cargando
        }
        estado.cursor = nil
        estado.solicitud = nil
        estado.filtroLocal = nil
        estado.modalidades = proveedor == .civitai ? modalidades : []
        estado.paginasVacias = 0
        estado.capturado = nil
        estado.descartados = 0
        estado.notaBusqueda = nil
        asignar(estado, a: proveedor)

        // Las opciones de los filtros no hacen falta para buscar: la lista no las espera.
        if proveedor == .civitai, enumsCivitai == nil { Task { await cargarEnums() } }

        let solicitud = SolicitudesCatalogo.buscar(
            proveedor: proveedor, consulta: consulta, cursor: nil, filtros: filtros,
            modalidades: modalidades,
            soloVigentes: SolicitudesCatalogo.convieneLoVigente(consulta: consulta, filtros: filtros, modalidades: modalidades)
        )
        do {
            try await ejecutar(solicitud, proveedor: proveedor, anadir: false, generacion: generacion)
        } catch {
            guard esVigente(generacion, proveedor) else { return }
            // El despliegue verificado exige un cursor firmado para consultas
            // Civitai con texto. Sin fallback, ese proveedor quedaría vacío.
            guard proveedor == .civitai, !consulta.isEmpty,
                  casoTextoSinCursor(error) else {
                marcar(error, proveedor: proveedor)
                return
            }
            // Parte del estado vigente, no de la copia anterior al `await`.
            var fallback = self.estado(proveedor)
            fallback.notaBusqueda = TextosZona02a.t("zona02a.almacenexploradorswift.001", String(describing: (consulta)))
            asignar(fallback, a: proveedor)
            let sinConsulta = SolicitudesCatalogo.buscar(
                proveedor: proveedor, consulta: "", cursor: nil, filtros: filtros,
                modalidades: modalidades
            )
            do {
                try await ejecutar(sinConsulta, proveedor: proveedor, anadir: false,
                                   filtroLocal: consulta, generacion: generacion)
            } catch {
                guard esVigente(generacion, proveedor) else { return }
                marcar(error, proveedor: proveedor)
            }
        }
    }

    /// Página siguiente con el cursor opaco del backend y los mismos filtros.
    /// Solo Civitai avanza solo: si el filtro aplicado (texto local o modalidad
    /// en la consulta) deja la página vacía, pide hasta 20 páginas más antes de
    /// declarar el vacío.
    public func cargarMas(proveedor: ProveedorCatalogo) async {
        let actual = estado(proveedor)
        guard actual.fase != .cargandoMas else { return }
        guard let cursor = actual.cursor, let anterior = actual.solicitud else { return }
        let generacion = generaciones[proveedor] ?? 0
        var paginasVacias = actual.paginasVacias
        var estadoCarga = actual
        estadoCarga.fase = .cargandoMas
        asignar(estadoCarga, a: proveedor)
        var solicitud = SolicitudesCatalogo.conCursor(anterior, cursor: cursor)
        while true {
            let visiblesAntes = estado(proveedor).items.count
            do {
                try await ejecutar(solicitud, proveedor: proveedor, anadir: true,
                                   filtroLocal: actual.filtroLocal, generacion: generacion)
            } catch {
                guard esVigente(generacion, proveedor) else { return }
                marcar(error, proveedor: proveedor)
                return
            }
            guard esVigente(generacion, proveedor) else { return }
            var vigente = estado(proveedor)
            let creció = vigente.items.count > visiblesAntes
            // Solo Civitai, solo con un filtro que estrecha la consulta y solo si
            // la página no aportó nada. Toda consulta con texto estrecha: la
            // verificación descarta lo que no la contiene en cada página.
            let estrecha = !vigente.consulta.isEmpty || vigente.filtroLocal != nil
                || !vigente.modalidades.isEmpty
            guard proveedor == .civitai, estrecha, !creció,
                  let siguiente = vigente.cursor else {
                if estrecha { vigente.paginasVacias = paginasVacias }
                asignar(vigente, a: proveedor)
                return
            }
            paginasVacias += 1
            guard PaginacionCivitai.debeAvanzar(visibles: 0, cursor: siguiente,
                                                paginasPedidas: paginasVacias, cargando: false) else {
                vigente.paginasVacias = paginasVacias
                asignar(vigente, a: proveedor)
                return
            }
            solicitud = SolicitudesCatalogo.conCursor(vigente.solicitud ?? anterior, cursor: siguiente)
        }
    }

    private func ejecutar(
        _ solicitud: SolicitudExplorar, proveedor: ProveedorCatalogo, anadir: Bool,
        filtroLocal: String? = nil, generacion: Int
    ) async throws {
#if !BRIDA_SIN_CAPTURAS
        if SemillaCapturaRed.activa() {
            await SemillaCapturaRed.esperarLatencia()
            if let destino = SemillaCapturaRed.fallo(),
               (destino == .hf && proveedor == .hf) || (destino == .civitai && proveedor == .civitai) {
                throw SemillaCapturaRed.errorCatalogo(destino)
            }
        }
#endif
        let respuesta = try await cliente.explorar(solicitud)
        guard esVigente(generacion, proveedor) else { return }
        var estado = estado(proveedor)
        // La consulta vigente se verifica siempre, no solo en el respaldo de
        // Civitai: el proveedor ordena por tendencia y su búsqueda es difusa, así
        // que la página puede traer modelos que no contienen lo escrito. Lo que
        // no coincide no se presenta como respuesta; se cuenta para explicarlo.
        let consulta = estado.consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        let aguja = filtroLocal ?? (consulta.isEmpty ? nil : consulta)
        var nuevos = respuesta.items
        if let aguja {
            let verificados = CoincidenciaConsulta.filtrar(nuevos, consulta: aguja)
            estado.descartados += nuevos.count - verificados.count
            nuevos = verificados
        }
        if anadir {
            let conocidos = Set(estado.items.map(\.id))
            estado.items += nuevos.filter { !conocidos.contains($0.id) }
        } else {
            estado.items = nuevos
        }
        estado.cursor = respuesta.siguienteCursor
        estado.filtroLocal = filtroLocal
        estado.solicitud = solicitud
        estado.capturado = respuesta.capturado
        estado.avisoParcial = tieneFiltrosLocales(estado.filtros)
        if filtroLocal == nil, let aguja, estado.descartados > 0 {
            estado.notaBusqueda = TextosZona02a.t("zona02a.almacenexploradorswift.002", String(describing: (FormatoNumeros.entero(estado.descartados))), String(describing: (aguja)))
        }
        estado.fase = nuevos.isEmpty && !anadir ? .vacio : .listo
        estado.desdePortada = false
        asignar(estado, a: proveedor)
        if !anadir { guardarPortada(proveedor) }
        if proveedor == .hf { comprobarEncajes() }
        MedicionArranque.registrar("datos-listos", seccion: proveedor.rawValue, origen: "vivo")
    }

    private func marcar(_ error: Error, proveedor: ProveedorCatalogo) {
        var estado = estado(proveedor)
        estado.fase = Self.fase(para: error)
        asignar(estado, a: proveedor)
    }

    private func esVigente(_ generacion: Int, _ proveedor: ProveedorCatalogo) -> Bool {
        (generaciones[proveedor] ?? 0) == generacion
    }

    private func casoTextoSinCursor(_ error: Error) -> Bool {
        guard case let .fallo(codigo, mensaje) = error as? ErrorCatalogo else { return false }
        return codigo == "entrada" && mensaje.contains("cursor")
    }

    /// Sin enums los menús «Tipo» y «Modelo base» quedan vacíos: el fallo se
    /// nombra para que la vista lo explique; la próxima búsqueda lo reintenta.
    func cargarEnums() async {
        do {
            let respuesta = try await cliente.explorar(SolicitudesCatalogo.enums())
            enumsCivitai = respuesta.enums
            errorEnums = respuesta.enums == nil
                ? TextosZona02a.t("zona02a.almacenexploradorswift.003") : nil
        } catch {
            errorEnums = TextosZona02a.t("zona02a.almacenexploradorswift.004")
        }
    }

    func asignar(_ valor: EstadoListado, a proveedor: ProveedorCatalogo) {
        switch proveedor {
        case .hf: hf = valor
        case .civitai: civitai = valor
        }
    }

    private func tieneFiltrosLocales(_ filtros: FiltrosExplorador) -> Bool {
        filtros.formato != nil || filtros.cuantizacion != nil || filtros.tamano != nil
            || filtros.licencia != nil || filtros.cabeAhora != nil
            || !filtros.permisosComerciales.isEmpty
    }
}
