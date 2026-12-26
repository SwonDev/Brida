//
//  VistaNovedadesX.swift — panel «Lo que se comenta» (solo lectura)
//
//  Con la lectura de la caché `novedades-x --json` (nunca `--refrescar`): autor,
//  fecha publicada relativa, resumen, enlace (se abre con clic explícito) y el
//  modelo o motor vinculado. El canal se muestra tal cual viene del backend: si
//  no está verificado se dice «Canal no verificado». Si X no está disponible,
//  el estado y la causa del backend se muestran tal cual (requiere_sesion,
//  limite, sin_configurar). Sin el programa que lee X (no_disponible) no hay fallo
//  que reintentar: se explica y se lleva a lo guardado. El botón «Actualizar» vuelve a leer
//  la caché; nunca inventa un próximo permitido: lo muestra solo si el backend
//  lo publica. La recopilación real la gestiona el backend (una vez por hora);
//  la app no la fuerza.
//
//  El estado vive en `AlmacenNovedadesX`: la fase inicial es `.inicial`, no
//  «cargando», para que el primer `cargar()` al aparecer la vista siempre entre.
//  Cada fase tiene su superficie: esqueleto (inicial/cargando sin datos), lista
//  (listo), vacío explícito (vacío) y error con reintento (error).
//
import AppKit
import GestorModelosCore
import SwiftUI

struct VistaNovedadesX: View {
    @State private var almacen: AlmacenNovedadesX
    @Environment(EstadoSecciones.self) private var secciones
    private let prepararPlan: ((EntradaPlanCatalogo, String, String?) -> Void)?
    /// Recibe el catálogo solo cuando la respuesta lo trae; nil deja el que ya hay.
    private let actualizarCatalogo: ((Int?, [FichaCatalogoMotor]?) -> Void)?

    init(almacen: AlmacenNovedadesX = AlmacenNovedadesX(), prepararPlan: ((EntradaPlanCatalogo, String, String?) -> Void)? = nil,
         actualizarCatalogo: ((Int?, [FichaCatalogoMotor]?) -> Void)? = nil) {
        _almacen = State(initialValue: almacen)
        self.prepararPlan = prepararPlan
        self.actualizarCatalogo = actualizarCatalogo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            cabecera
            contenido
        }
        .accessibilityElement(children: .contain)
        .task { await cargar() }
    }

    // MARK: - Cabecera

    private var cabecera: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            IconoPixel(.asistente).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
            EtiquetaBrida(TextosZona02d.t("novedades-x.titulo"))
            if let resp = almacen.respuesta, !sinLector {
                Text(resp.canal?.verificado == true ? TextosZona02d.t("novedades-x.canal-verificado") : TextosZona02d.t("novedades-x.canal-no-verificado"))
                    .font(Estilo.procedencia)
                    .foregroundStyle(resp.canal?.verificado == true ? Estilo.textoSecundario : Estilo.estadoTrabajando)
                    .tooltipBrida(TextosZona02d.t("novedades-x.canal-ayuda"))
            }
            Spacer(minLength: 0)
            Button {
                Task { await cargar() }
            } label: {
                Text(almacen.cargando ? TextosZona02d.t("novedades-x.leyendo") : TextosZona02d.t("novedades-x.releer"))
                    .font(Estilo.mono(12))
                    .foregroundStyle(almacen.cargando ? Estilo.textoSecundario : Estilo.acento)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            .disabled(almacen.cargando)
            .accessibilityLabel(TextosZona02d.t("novedades-x.releer-accesible"))
            .tooltipBrida(TextosZona02d.t("novedades-x.releer-ayuda"))
        }
    }

    private var sinLector: Bool {
        if case .sinLector = almacen.fase { true } else { false }
    }

    // MARK: - Contenido

    @ViewBuilder
    private var contenido: some View {
        switch almacen.fase {
        case .inicial, .cargando:
            if let resp = almacen.respuesta {
                // Relectura con datos a la vista: se conserva la lista anterior.
                lista(resp)
            } else {
                EsqueletoBrida(forma: .lineas, seccion: TextosZona02d.t("novedades-x.esqueleto"))
            }
        case .listo:
            if let resp = almacen.respuesta {
                lista(resp)
            } else {
                EsqueletoBrida(forma: .lineas, seccion: TextosZona02d.t("novedades-x.esqueleto"))
            }
        case .vacio:
            EstadoSinDatos(
                titulo: TextosZona02d.t("novedades-x.vacio-titulo"),
                causa: TextosZona02d.t("novedades-x.vacio-causa"),
                esError: false,
                accion: TextosZona02d.t("ux.volver-a-leer")
            ) { Task { await cargar() } }
        case let .sinLector(motivo):
            EstadoSinDatos(
                titulo: TextosZona02e.t("x.sin-lector.titulo"),
                causa: motivo,
                esError: false,
                accion: TextosZona02e.t("x.sin-lector.accion")
            ) { if let x = Seccion.todasPorId["x"] { secciones.seleccionar(x) } }
        case let .error(motivo):
            EstadoSinDatos(
                titulo: almacen.respuesta == nil
                    ? TextosZona02d.t("novedades-x.error-titulo")
                    : TextosZona02d.t("novedades-x.no-disponible"),
                causa: motivo,
                esError: true,
                accion: TextosZona02d.t("ux.volver-a-leer")
            ) { Task { await cargar() } }
        }
    }

    // MARK: - Lista de entradas

    private func lista(_ resp: RespuestaNovedadesX) -> some View {
        // Las fichas accionables quedan dentro del tramo visible aunque sean antiguas.
        let ordenadas = resp.items.filter { $0.destino != nil } + resp.items.filter { $0.destino == nil }
        let visibles = Array(ordenadas.prefix(12))
        return VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 0) {
                ReglaBrida()
                ForEach(Array(visibles.enumerated()), id: \.offset) { indice, item in
                    filaComentario(item)
                        .padding(.vertical, 6)
                    if indice < visibles.count - 1 { ReglaBrida() }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                if let destinos = resp.destinos {
                    Text(textoDestinos(destinos))
                }
                Text(TextosZona02d.t("novedades-x.leido", resp.capturado.map { MarcaFrescura.desde(texto: $0, fuente: "caché de novedades-x", tipo: .archivoGuardado).resumen() } ?? TextosZona02d.t("novedades-x.sin-fecha")))
                if let aviso = resp.aviso {
                    Text(aviso).foregroundStyle(Estilo.estadoTrabajando)
                }
            }
            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        }
    }

    /// Una cifra resume la cobertura sin repetir el total de entradas en varias líneas.
    private func textoDestinos(_ destinos: ResumenDestinosX) -> String {
        TextosZona02d.t("novedades-x.con-ficha", "\(FormatoNumeros.entero(destinos.conFicha))", "\(FormatoNumeros.entero(destinos.total))")
    }

    private func filaComentario(_ item: ItemNovedadX) -> some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    etiquetasTipo(item.tipo)
                    if let nombre = item.nombre, !nombre.isEmpty {
                        Text(nombre).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let resumen = item.resumen, !resumen.isEmpty {
                    Text(resumen)
                        .font(Estilo.descripcion)
                        .foregroundStyle(Estilo.textoCuerpo)
                        .lineLimit(2)
                        .tooltipBrida(resumen)
                }
                accionesDestino(item)
            }
            Spacer(minLength: Estilo.espacioGrupo)
            VStack(alignment: .trailing, spacing: 4) {
                // Autor y fecha comparten una línea: el panel es secundario.
                let autor = item.autor?.trimmingCharacters(in: .whitespacesAndNewlines)
                Text([autor?.isEmpty == false ? autor : nil, fechaRelativa(item.fecha)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(Estilo.procedencia)
                    .foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
                    .tooltipBrida(item.autor)
                enlace(item.enlace)
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func etiquetasTipo(_ tipo: String?) -> some View {
        if let tipo, !tipo.isEmpty {
            EtiquetaBrida(tipo == "motor" ? TextosZona02d.t("comun.motor") : TextosZona02d.t("comun.modelo"))
                .accessibilityHidden(true)
        }
    }

    private func fechaRelativa(_ texto: String?) -> String {
        guard let fecha = FormatoNumeros.parsearFecha(texto) else { return TextosZona02d.t("novedades-x.fecha-no-disponible") }
        return MarcaFrescura.antiguedad(fecha)
    }

    private func cargar() async {
        await almacen.cargar()
        actualizarCatalogo?(almacen.respuesta?.catalogoVersion, almacen.respuesta?.catalogoMotores)
    }

    /// La ficha y el plan solo se ofrecen cuando el backend entregó un destino
    /// tipado y la URL vuelve a pasar la allowlist local de dominios.
    @ViewBuilder
    private func accionesDestino(_ item: ItemNovedadX) -> some View {
        if let destino = item.destino {
            HStack(spacing: Estilo.espacioControl) {
                if let url = EnlacesBrida.seguro(destino.url, hosts: [
                    "huggingface.co", "www.huggingface.co", "civitai.com", "www.civitai.com",
                    "github.com", "www.github.com",
                ]) {
                    Link(destination: url) {
                        Text(TextosZona02d.t("inicio.abrir-ficha")).font(Estilo.mono(11)).foregroundStyle(Estilo.acento)
                            .padding(.vertical, 3).contentShape(Rectangle())
                    }
                    .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
                    .accessibilityLabel(TextosZona02d.t("novedades-x.abrir-ficha-de", item.nombre ?? TextosZona02d.t("novedades-x.recurso")))
                }
                if let plan = Self.planB2(para: item), let prepararPlan {
                    Button(TextosZona02d.t("novedades-x.planificar")) {
                        prepararPlan(plan.entrada, item.nombre ?? destino.identificador ?? TextosZona02d.t("novedades-x.recurso-titulo"), plan.modalidad)
                    }
                    .buttonStyle(.bridaSecundario)
                    .tooltipBrida(TextosZona02d.t("novedades-x.planificar-ayuda"))
                    .accessibilityLabel(TextosZona02d.t("novedades-x.preparar-plan-para", item.nombre ?? TextosZona02d.t("novedades-x.recurso")))
                }
            }
        }
    }

    /// Plan de `planificar` de una ficha de X: exige destino HF o Civitai tipado y una
    /// modalidad canónica.
    static func planB2(para item: ItemNovedadX) -> (entrada: EntradaPlanCatalogo, modalidad: String)? {
        guard let entrada = item.destino?.entradaPlan,
              let modalidad = modalidadPlanB2(item.modalidad) else { return nil }
        return (entrada, modalidad)
    }

    /// El tipo «motor/modelo» no es una modalidad; sin una clave conocida no hay plan de
    /// `planificar`.
    static func modalidadPlanB2(_ clave: String?) -> String? {
        guard let clave else { return nil }
        switch ModalidadBrida.desdeClave(clave) {
        // El plan de `planificar` reúne voz y audio general en una sola
        // modalidad.
        case .audio: return ModalidadBrida.audioVoz.rawValue
        // El plan de `planificar` no admite estas modalidades: rechazaría la
        // petición.
        case .sfx, .vector, .otro, nil: return nil
        case let modalidad?: return modalidad.rawValue
        }
    }

    /// El enlace se abre solo con clic explícito; el resto de la fila no navega.
    @ViewBuilder
    private func enlace(_ raw: String?) -> some View {
        if let url = EnlacesBrida.seguro(raw, hosts: ["x.com", "www.x.com"]) {
            Link(destination: url) {
                HStack(spacing: 4) {
                    IconoPixel(.abrirFuera).foregroundStyle(Estilo.acento)
                    Text(TextosZona02d.t("comun.abrir")).font(Estilo.mono(11))
                }
                .foregroundStyle(Estilo.acento)
                .contentShape(Rectangle())
            }
            .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
            .accessibilityLabel(TextosZona02d.t("novedades-x.abrir-comentario"))
        }
    }
}
