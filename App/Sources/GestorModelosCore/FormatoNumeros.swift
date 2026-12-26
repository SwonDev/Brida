//
//  FormatoNumeros.swift — formatos visibles según el idioma activo
//
//  Cifras, fechas, contexto y plurales salen de aquí para que la misma
//  magnitud se vea igual en todas las pantallas. Decisiones de producto:
//  - decimales con coma y, como mucho, un decimal («94,5 tok/s»);
//  - fecha española `dd/MM/yy HH:mm` en 24 h y hora local («27/11/26 13:28»);
//  - contexto abreviado en K/M: 262.144 tokens se ve «256K», 1.048.576 «1M»;
//  - plurales con el número delante: «1 archivo», «3 archivos»;
//  - disco y descargas (`bytes`) cuentan de 1.000 en 1.000, como el Finder y Hugging Face;
//    la memoria (`gib`, `memoria`), de 1.024 en 1.024, como el Monitor de Actividad.
//

import Foundation

public enum FormatoNumeros {
    /// Claves que el catálogo debe mantener traducidas para los tres idiomas.
    public static let clavesCatalogo = [
        "licencia.captura.prepararFallo", "licencia.listas.activarFallo", "licencia.listas.bloqueFaltante",
        "licencia.listas.avisoFaltante", "licencia.listas.nombreDesconocido", "licencia.navegacion.destinoBloqueado",
        "licencia.apertura.titulo", "licencia.apertura.noSegura", "licencia.apertura.mensajeExterno",
        "licencia.navegacion.respuestaBloqueada", "licencia.navegacion.descargaBloqueada",
        "conteo.formato", "conteo.archivos.uno", "conteo.archivos.otros",
        "copia.preparar.fallo", "copia.programada.preparar.fallo", "copia.secciones.sinMedir",
        "formato.sinDato", "formato.sinFecha", "formato.contexto-de",
        "formato.cargado-desde-hora", "formato.cargado-desde-fecha",
        "mapa.eje.modalidad", "mapa.eje.proveedor", "mapa.eje.motor", "mapa.carpetas",
        "mapa.modelos-locales", "mapa.sin-uso", "mapa.otro", "mapa.decision",
        "mapa.imagen", "mapa.texto", "mapa.sin-clasificar", "mapa.sin-motor", "mapa.datos", "memoria.reposo.frase", "memoria.reposo.al-contestar",
        "mapa.nota-modalidad", "mapa.embeddings", "rendimiento.unidad.imagen", "rendimiento.unidad.video", "rendimiento.unidad.generacion",
        "rendimiento.unidad.paso", "rendimiento.unidad.audio", "rendimiento.unidad.carga", "rendimiento.unidad.respuesta",
        "hf.orden.tendencias", "hf.orden.descargas", "hf.orden.gustos",
        "hf.orden.creados", "hf.orden.actualizados",
        "recomendados.embeddings.sin-comparar", "recomendados.perfil.estado.mas-rapido",
        "recomendados.orden.uso", "recomendados.orden.velocidad", "recomendados.orden.tamano", "recomendados.razon.usado-uno",
        "recomendados.razon.usado-otros",
        "recomendados.razon.compacto", "recomendados.razon.cabe",
        "recomendados.orden.conveniencia", "recomendados.eleccion.por-valoracion", "recomendados.eleccion.memoria",
        "recomendados.eleccion.ritmo.rapido", "recomendados.eleccion.ritmo.fluido", "recomendados.eleccion.ritmo.lento",
        "recomendados.ritmo.rapido", "recomendados.ritmo.fluido", "recomendados.ritmo.lento",
        "en-marcha.memoria-de", "en-marcha.al-menos",
        "recomendados.perfil.titulo", "recomendados.perfil.texto", "recomendados.perfil.codigo",
        "recomendados.perfil.vision", "recomendados.perfil.no_disponible",
        "recomendados.perfil.estado.recomendado", "recomendados.perfil.estado.sin_linea_base",
        "recomendados.perfil.estado.sin_dato",
        "recomendados.embeddings.titulo", "recomendados.embeddings.modalidad.texto_codigo",
        "recomendados.embeddings.modalidad.imagen", "recomendados.embeddings.modalidad.audio",
        "recomendados.embeddings.modalidad.video", "recomendados.embeddings.estado.cambio",
        "recomendados.embeddings.estado.mantiene",
        "asistente.adjuntos.limite",
        "asistente.adjuntos.error.cifrado",
        "asistente.adjuntos.error.contenido-activo",
        "asistente.adjuntos.error.danado",
        "asistente.adjuntos.error.demasiadas-paginas",
        "asistente.adjuntos.error.demasiado-grande",
        "asistente.adjuntos.error.demasiado-texto",
        "asistente.adjuntos.error.ilegible",
        "asistente.adjuntos.error.imagen-demasiado-grande",
        "asistente.adjuntos.error.no-coincide",
        "asistente.adjuntos.error.sin-permiso",
        "asistente.adjuntos.error.sin-texto",
        "asistente.adjuntos.error.vacio",
        "asistente.adjuntos.pagina",
        "asistente.adjuntos.recorte",
        "b20.ocupante.ocupa", "b20.ocupante.crece",
        "barra.servicios.titulo", "barra.servicios.ayuda", "idiomas.no-declara", "idiomas.sin-dato",
        "lora.listo", "lora.cancelar", "lora.probar-estudio", "lora.vacio",
        "lora.metrica", "lora.aviso-medicion", "lora.etiqueta-entrenar",
        "motores.vacio.filtro", "motores.vacio.filtro.ayuda",
        "motores.medida.historica", "motores.medida.sin-medida",
        "motores.modalidad.sin-clasificar", "motores.estado.etiqueta",
        "motores.mtplx.salud.ausente", "motores.mtplx.salud.consultar",
        "motores.mtplx.smode.noValido", "motores.mtplx.smode.desactivado",
        "motores.mtplx.smode.conPerdida", "motores.mtplx.smode.guardadoNoValido",
        "frescura.capturado-hoy",
        "modalidad.audio", "modalidad.vectorial",
        "formato.pasivo.onnx", "formato.pasivo.tflite", "formato.pasivo.mlxfn",
        "subtipo.audio.voz", "subtipo.audio.transcripcion", "subtipo.audio.musica",
        "subtipo.audio.efectos", "subtipo.audio.separacion", "subtipo.audio.mejora",
        "subtipo.vector.imagen-a-svg", "subtipo.ocr",
        "x.ficha.abrir-en-x", "x.ficha.abrir-publicacion", "x.ficha.cerrar",
        "x.ficha.cerrar-ficha", "x.ficha.etiqueta", "x.ficha.evidencia",
        "x.ficha.guardado-el", "x.ficha.vigencia",
        "x.guardados.ver-ficha", "x.guardados.etiqueta-fila",
        "x.buzon.apartados",
        "x.buzon.entendido",
        "x.buzon.ilegible",
        "x.buzon.pendientes",
        "x.buzon.titulo",
        "x.buzon.titulo-ilegible",
        "x.fallo.ocupado",
        "x.origen.hoja",
        "x.origen.navegador",
        "almacenamiento.troncal.cambiar", "almacenamiento.troncal.sinConfigurar",
        "almacenamiento.troncal.variosCandidatos",
        "estudio.audio.acciones.accesible", "estudio.audio.atajo.retorno",
        "estudio.audio.audio.etiqueta", "estudio.audio.bloqueo.codificador",
        "estudio.audio.bloqueo.codificador.elegir", "estudio.audio.bloqueo.comfyui",
        "estudio.audio.bloqueo.descripcion", "estudio.audio.bloqueo.entrada",
        "estudio.audio.bloqueo.inventario", "estudio.audio.bloqueo.inventario.audio",
        "estudio.audio.bloqueo.inventario.reintentar", "estudio.audio.bloqueo.modelo.elegir",
        "estudio.audio.bloqueo.modelo.instalar", "estudio.audio.bloqueo.receta",
        "estudio.audio.bloqueo.recuperacion", "estudio.audio.cancelar",
        "estudio.audio.carga.modelos", "estudio.audio.codificador.buscar",
        "estudio.audio.codificador.faltante", "estudio.audio.codificador.label",
        "estudio.audio.codificador.menu",
        "estudio.audio.denoise", "estudio.audio.descripcion",
        "estudio.audio.descripcion.placeholder",
        "estudio.audio.duracion", "estudio.audio.duracion.pasos",
        "estudio.audio.duracion.pasos.denoise", "estudio.audio.duracion.real",
        "filtro.tamano.hasta", "filtro.tamano.mas",
        "estudio.audio.entrada.ayuda", "estudio.audio.entrada.cancelar",
        "estudio.audio.entrada.confirmar", "estudio.audio.entrada.confirmar.titulo",
        "estudio.audio.entrada.copiada", "estudio.audio.entrada.error",
        "estudio.audio.entrada.label", "estudio.audio.entrada.quitar",
        "estudio.audio.entrada.soltar", "estudio.audio.enviando",
        "estudio.audio.error.trabajo.crear", "estudio.audio.estado.cancelado",
        "estudio.audio.estado.cancelando", "estudio.audio.estado.cola",
        "estudio.audio.estado.completado", "estudio.audio.estado.error",
        "estudio.audio.estado.generando", "estudio.audio.generar",
        "estudio.audio.generar.accesible", "estudio.audio.inventario.error.titulo",
        "estudio.audio.licencia.accesible", "estudio.audio.licencia.comercial.limite",
        "estudio.audio.licencia.comercial.revisa", "estudio.audio.licencia.confirma",
        "estudio.audio.licencia.descarga_publica", "estudio.audio.licencia.gemma.aviso",
        "estudio.audio.licencia.gemma.enlace", "estudio.audio.licencia.nombre",
        "estudio.audio.licencia.stability.enlace",
        "estudio.audio.modelo.label",
        "estudio.audio.modelo.vacio.titulo", "estudio.audio.parametros", "estudio.audio.pasos",
        "estudio.audio.progreso.accesible", "estudio.audio.resultado",
        "estudio.audio.resultado.asistente", "estudio.audio.salida.formato",
        "estudio.audio.salida.formato.transform", "estudio.audio.semilla",
        "estudio.audio.sin_audio.cancelado", "estudio.audio.sin_audio.error",
        "estudio.audio.sin_audio.sin_archivo", "estudio.audio.vacio", "estudio.modo.audio",
        "estudio.modo.texto", "estudio.texto.acciones.accesible",
        "estudio.texto.atajo.retorno", "estudio.texto.bloqueo.carga",
        "estudio.texto.bloqueo.error",
        "estudio.texto.bloqueo.modelo",
        "estudio.texto.bloqueo.prompt", "estudio.texto.bloqueo.sin_motor",
        "estudio.texto.carga.modelos",
        "estudio.texto.descripcion", "estudio.texto.error.contenido",
        "estudio.texto.error.contrato", "estudio.texto.error.desconocido",
        "estudio.texto.error.entrada", "estudio.texto.error.motor",
        "estudio.texto.error.ocupado", "estudio.texto.error.orden",
        "estudio.texto.error.salida_vacia",
        "privacidad.exa", "busqueda-web.sin-contrato", "motores.propia.titulo", "motores.propia.texto", "motores.propia.accion",
        "estudio.texto.encendiendo", "estudio.texto.generando", "estudio.texto.modelo.se-enciende",
        "estudio.texto.generar", "estudio.texto.generar.accesible",
        "estudio.texto.inventario.error.titulo", "estudio.texto.max_tokens",
        "estudio.texto.modelo.cargado",
        "estudio.texto.modelo.contexto", "estudio.texto.modelo.label",
        "estudio.texto.modelo.ninguno",
        "estudio.texto.modelo.ocupado", "estudio.texto.modelo.pesos",
        "estudio.texto.modelo.resumen", "estudio.texto.parametros",
        "estudio.texto.prompt.placeholder",
        "estudio.texto.resultado", "estudio.texto.resultado.asistente",
        "estudio.texto.resultado.copiado", "estudio.texto.resultado.copiar",
        "estudio.texto.resultado.metricas", "estudio.texto.resultado.metricas.tokens",
        "estudio.texto.resultado.modelo", "estudio.texto.resultado.sin_tokens",
        "estudio.texto.resultado.vacio",
        "estudio.texto.sin_motor.titulo", "estudio.texto.sistema.label",
        "estudio.texto.sistema.placeholder", "estudio.texto.temperatura",
        "estudio.texto.top_p",
        "estudio.sfx.acciones.accesible", "estudio.sfx.atajo.retorno", "estudio.sfx.audio.etiqueta",
        "estudio.sfx.bloqueo.codificador", "estudio.sfx.bloqueo.codificador.elegir",
        "estudio.sfx.bloqueo.comfyui", "estudio.sfx.bloqueo.descripcion", "estudio.sfx.bloqueo.inventario",
        "estudio.sfx.bloqueo.inventario.reintentar", "estudio.sfx.bloqueo.inventario.sfx",
        "estudio.sfx.bloqueo.modelo.elegir", "estudio.sfx.bloqueo.modelo.instalar",
        "estudio.sfx.bloqueo.receta", "estudio.sfx.bloqueo.recuperacion", "estudio.sfx.cancelar",
        "estudio.sfx.carga.modelos", "estudio.sfx.codificador.buscar", "estudio.sfx.codificador.faltante",
        "estudio.sfx.codificador.label", "estudio.sfx.codificador.menu",
        "estudio.sfx.descripcion.placeholder", "estudio.sfx.duracion",
        "estudio.sfx.duracion.pasos", "estudio.sfx.duracion.real", "estudio.sfx.enviando",
        "estudio.sfx.error.trabajo.crear", "estudio.sfx.estado.cancelado", "estudio.sfx.estado.cancelando",
        "estudio.sfx.estado.cola", "estudio.sfx.estado.completado", "estudio.sfx.estado.error",
        "estudio.sfx.estado.generando", "estudio.sfx.generar", "estudio.sfx.generar.accesible",
        "estudio.sfx.inventario.error.titulo", "estudio.sfx.licencia.accesible",
        "estudio.sfx.licencia.comercial.limite", "estudio.sfx.licencia.comercial.revisa",
        "estudio.sfx.licencia.confirma", "estudio.sfx.licencia.descarga_publica",
        "estudio.sfx.licencia.gemma.aviso", "estudio.sfx.licencia.gemma.enlace",
        "estudio.sfx.licencia.nombre", "estudio.sfx.licencia.stability.enlace",
        "estudio.sfx.modelo.label",
        "estudio.sfx.modelo.vacio.titulo", "estudio.sfx.parametros", "estudio.sfx.pasos",
        "estudio.sfx.progreso.accesible", "estudio.sfx.resultado", "estudio.sfx.resultado.asistente",
        "estudio.sfx.salida.formato", "estudio.sfx.semilla", "estudio.sfx.sin_audio.cancelado",
        "estudio.sfx.sin_audio.error", "estudio.sfx.sin_audio.sin_archivo", "estudio.sfx.vacio",
        "estudio.audio.estilo.etiqueta", "estudio.audio.estilo.indicacion",
        "estudio.audio.galeria.titulo", "estudio.audio.galeria.vacio",
        "estudio.texto.estilo.etiqueta", "estudio.texto.estilo.indicacion",
        "core.almacen.este-mac", "core.almacen.papel.principal", "core.almacen.papel.modelos-mac", "core.almacen.papel.sistema",
        "core.almacen.papel.sin-verificar", "core.almacen.tipo.interno", "core.almacen.tipo.externo",
        "core.almacen.tipo.red", "core.almacen.origen.modelo", "core.almacen.origen.solo-motor",
        "core.almacen.origen.motor", "core.almacen.conteo.uno", "core.almacen.conteo.varios",
        "core.almacen.error-lista", "core.almacen.aviso.principal-ausente",
        "core.almacen.aviso.otro-ausente", "core.almacen.aviso.otro-ausente-con-principal",
        "core.almacen.aviso.sin-carpeta", "core.almacen.valor.no-conectado", "core.almacen.valor.falta-carpeta",
        "core.almacenamiento.a", "core.almacenamiento.a.generico", "core.almacenamiento.de",
        "core.almacenamiento.de.generico", "core.almacenamiento.en", "core.almacenamiento.en.generico",
        "core.almacenamiento.generico", "core.almacenamiento.generico.inicio",
        "core.almacenamiento.generico.titulo", "core.primera-ejecucion.elegir-biblioteca",
        "core.seccion.actividad.ayuda", "core.seccion.actividad.titulo",
        "core.seccion.actividad.vacio", "core.seccion.ajustes.ayuda", "core.seccion.ajustes.titulo",
        "core.seccion.ajustes.vacio", "core.seccion.asistente.ayuda", "core.seccion.asistente.titulo",
        "core.seccion.asistente.vacio", "core.seccion.civitai.ayuda", "core.seccion.civitai.titulo",
        "core.seccion.civitai.vacio", "core.seccion.cuentas.ayuda", "core.seccion.cuentas.titulo",
        "core.seccion.cuentas.vacio", "core.seccion.descargas.ayuda", "core.seccion.descargas.titulo",
        "core.seccion.descargas.vacio", "core.seccion.estudio.ayuda", "core.seccion.estudio.titulo",
        "core.seccion.estudio.vacio", "core.seccion.etiqueta-accesible", "core.seccion.etiqueta-detalle",
        "core.seccion.favoritos.ayuda", "core.seccion.favoritos.titulo", "core.seccion.favoritos.vacio",
        "core.seccion.galeria.ayuda", "core.seccion.galeria.titulo", "core.seccion.galeria.vacio",
        "core.seccion.harnesses.ayuda", "core.seccion.harnesses.titulo", "core.seccion.harnesses.vacio",
        "core.seccion.hf.ayuda", "core.seccion.hf.titulo", "core.seccion.hf.vacio", "core.seccion.inicio.ayuda",
        "core.seccion.inicio.titulo", "core.seccion.inicio.vacio", "core.seccion.inventario.ayuda",
        "core.seccion.inventario.titulo", "core.seccion.inventario.vacio", "core.seccion.motores.ayuda",
        "core.seccion.motores.titulo", "core.seccion.motores.vacio", "core.seccion.almacenamiento.titulo", "core.seccion.almacenamiento.ayuda",
        "core.seccion.almacenamiento.vacio", "core.seccion.perfiles.ayuda", "core.seccion.perfiles.titulo",
        "core.seccion.perfiles.vacio", "core.seccion.proyectos.ayuda", "core.seccion.proyectos.titulo",
        "core.seccion.proyectos.vacio", "core.seccion.recomendados.ayuda", "core.seccion.recomendados.titulo",
        "core.seccion.recomendados.vacio", "core.seccion.semantica.ayuda", "core.seccion.semantica.titulo",
        "core.seccion.semantica.vacio", "core.seccion.trabajar.ayuda", "core.seccion.trabajar.titulo", "core.seccion.trabajar.vacio",
        "core.seccion.uso.ayuda", "core.seccion.uso.titulo",
        "core.seccion.uso.vacio", "core.seccion.x.ayuda", "core.seccion.x.titulo", "core.seccion.x.vacio",
        "frescura.actualizado", "frescura.ahora", "frescura.capturado-ayer", "frescura.capturado-fecha",
        "frescura.desconocida", "frescura.desconocida.titulo", "frescura.ejecucion",
        "frescura.ejecucion.desconocida", "frescura.hace-dias", "frescura.hace-horas", "frescura.hace-minutos",
        "frescura.sin-captura", "motores.nombre.lmstudio",
        "fechas.comprobado", "fechas.sin-comprobar", "rendimiento.benchmark-multimedia",
        "rendimiento.benchmark-publicado", "rendimiento.detalle.prueba-corta", "rendimiento.detalle.uso-real",
        "rendimiento.medidas.desactualizadas", "rendimiento.medidas.no-leidas", "rendimiento.medidas.sin-leer",
        "rendimiento.peticion", "rendimiento.peticiones", "rendimiento.sin-benchmark",
        "rendimiento.sin-benchmark-publicado",
        "harnesses.resumen.instancias.uno", "harnesses.resumen.instancias.otros", "harnesses.resumen.activas.uno",
        "harnesses.resumen.activas.otros", "harnesses.resumen.sin-confirmar", "harnesses.resumen.inactivas.uno",
        "harnesses.resumen.inactivas.otros", "harnesses.actividad.peticion", "harnesses.actividad.en-curso",
        "harnesses.actividad.gestor",
        "voz.mac.nombre", "voz.mac.error.voz-ausente", "voz.mac.error.sin-audio", "voz.mac.error.sin-respuesta",
        "suavizado.calidad.alta", "suavizado.calidad.equilibrada", "suavizado.calidad.rapida",
        "suavizado.color.bits", "suavizado.color.hdr", "suavizado.error.audio", "suavizado.error.cancelado",
        "suavizado.error.codec", "suavizado.error.destino", "suavizado.error.entrada",
        "suavizado.error.escritura", "suavizado.error.fueraDeGaleria", "suavizado.error.interpolacion",
        "suavizado.error.metal", "suavizado.error.plazo", "suavizado.error.sinDetalle",
        "suavizado.error.sinVideo",
        "motores.veto.hoja.detalle", "motores.veto.hoja.sin-prueba", "motores.veto.usar", "motores.veto.usar.ayuda",
        "motores.veto.usar.accesible", "motores.veto.titulo.bloqueo", "motores.veto.titulo.cve",
        "motores.veto.titulo.version", "motores.veto.titulo.persona", "motores.veto.titulo.entorno",
        "motores.veto.titulo.desconocida", "motores.veto.titulo.ilegible", "motores.veto.riesgo.bloqueo",
        "motores.veto.riesgo.cve", "motores.veto.riesgo.version", "motores.veto.riesgo.persona",
        "motores.veto.riesgo.entorno", "motores.veto.riesgo.desconocida", "motores.veto.riesgo.ilegible",
        "motores.veto.decidida.titulo", "motores.veto.decidida.ayuda", "motores.veto.deshacer",
        "motores.veto.deshaciendo", "motores.veto.deshacer.accesible", "motores.veto.deshacer.error",
        "motores.veto.segura.titulo", "motores.veto.segura.accion", "motores.anterior.texto", "motores.anterior.titulo", "motores.fijado.titulo", "motores.veto.avisos.titulo",
        "salud.puntuacion.sin-dato", "salud.falta-comprobar",
        "salud.cuenta.correcta-uno", "salud.cuenta.correcta-otros", "salud.cuenta.aviso-uno", "salud.cuenta.aviso-otros",
        "salud.cuenta.critica-uno", "salud.cuenta.critica-otros",
        "salud.causa.ninguna", "salud.causa.sin-clasificar", "salud.estado.correcto", "salud.estado.aviso",
        "salud.estado.critico", "salud.estado.no_aplica", "salud.estado.desconocido", "salud.categoria.motores",
        "salud.categoria.almacenamiento", "salud.categoria.backend",
        "salud.categoria.modelos", "salud.categoria.otros", "salud.causa.revision_aplazada",
        "salud.causa.volumen_sin_respuesta", "salud.causa.volumen_sin_verificar",
        "salud.causa.volumen_no_conectado", "salud.causa.sin_almacenamiento", "salud.causa.espacio_sin_medir",
        "salud.causa.espacio_critico", "salud.causa.espacio_bajo", "salud.causa.sin_motores",
        "salud.causa.motor_colgado", "salud.causa.motor_ausente", "salud.causa.motor_reinstalando",
        "salud.causa-con-nombre", "salud.causa-con-usos", "salud.uso.imagen", "salud.uso.video", "salud.uso.musica", "salud.uso.audio_voz",
        "salud.uso.3d", "salud.uso.embeddings", "salud.uso.texto", "salud.uso.codigo", "salud.uso.multimodal", "salud.causa.modelo_incompatible", "salud.causa.servicio_cerrado",
        "salud.causa.sin_modelos", "salud.causa.modelo_sin_verificar", "salud.causa.modelo_ausente",
        "salud.causa.modelo_corrupto", "salud.causa.catalogo_vacio", "salud.causa.vigilante_atrasado", "salud.causa.deteccion_distinta",
        "aviso.destino.arreglar", "aviso.destino.reparar", "aviso.destino.modelo", "aviso.destino.motor",
        "aviso.destino.almacenamiento", "aviso.destino.avisos", "aviso.destino.permiso", "barra.puerto.accion", "barra.puerto.activo",
        "barra.puerto.auto", "barra.puerto.automatico", "barra.puerto.fallo", "barra.puerto.fijado",
        "barra.puerto.fijar", "barra.puerto.menu", "barra.puerto.ocupado", "barra.puerto.pasar", "barra.puerto.sin-aplicar",
        "harness.almacen.ocupado", "harness.aviso.configuracion-propia", "harness.aviso.decisiones-ilegibles",
        "harness.aviso.sin-conectar", "harness.barra.abrir",
        "harness.barra.conectado", "harness.barra.descartar",
        "harness.diff.solo-eleccion", "harness.equipo-remoto", "harness.error.api.falta-orden",
        "harness.error.claves.cambio-concurrente",
        "harness.error.claves.configuracion-modificada", "harness.error.claves.enlace-no-verificable",
        "harness.error.claves.enlace-simbolico", "harness.error.claves.estado-no-valido",
        "harness.error.claves.falta-respaldo", "harness.error.claves.no-hay-cambios",
        "harness.error.claves.no-se-pudo-limpiar-respaldo",
        "harness.error.claves.permisos-originales-no-disponibles", "harness.error.claves.respaldo-modificado",
        "harness.error.claves.respaldo-sin-hash", "harness.error.claves.ruta-relativa-insegura",
        "harness.error.fusion.clave-ocupada", "harness.error.fusion.documento-no-valido",
        "harness.error.fusion.ruta-intermedia-no-es-objeto", "harness.error.fusion.ruta-no-encontrada",
        "harness.error.fusion.ruta-vacia", "harness.error.fusion.valor-modificado",
        "harness.error.perfil.archivo-ajeno", "harness.error.perfil.cambio-concurrente",
        "harness.error.perfil.enlace-simbolico", "harness.error.perfil.estado-no-valido",
        "harness.error.perfil.perfil-modificado", "harness.error.perfil.ruta-insegura",
        "harness.error.perfil.sin-cambios", "harness.ficha.cancelacion", "harness.ficha.claude-code.conexion",
        "harness.ficha.claude-code.evidencia", "harness.ficha.codex.conexion", "harness.ficha.codex.evidencia",
        "harness.ficha.documentacion-revisada", "harness.ficha.gemini-cli.conexion",
        "harness.ficha.hermes.capacidades", "harness.ficha.hermes.conexion", "harness.ficha.hermes.evidencia",
        "harness.ficha.hermes.mcp", "harness.ficha.hermes.metodo", "harness.ficha.hermes.permisos",
        "harness.ficha.mcode.conexion", "harness.ficha.mcode.evidencia", "harness.ficha.mcode.mcp",
        "harness.ficha.mcode.prueba", "harness.ficha.openclaw.capacidades", "harness.ficha.openclaw.conexion",
        "harness.ficha.openclaw.evidencia", "harness.ficha.openclaw.metodo", "harness.ficha.openclaw.permisos",
        "harness.ficha.prueba-agente", "harness.ficha.prueba-streaming", "harness.ficha.roo-code.causa",
        "harness.ficha.roo-code.conexion", "harness.ficha.roo-code.evidencia", "harness.ficha.roo-code.mcp",
        "harness.perfil.claude-code", "harness.perfil.cline", "harness.perfil.codex", "harness.perfil.gentle-ai",
        "harness.perfil.hermes", "harness.perfil.openclaw", "harness.perfil.proveedor",
        "harness.perfil.proveedor-descripcion", "tresd.ficha.faltan-pesos",
        "harness.persona.cambio",
        "harness.persona.desconocido",
        "harness.persona.editado",
        "harness.persona.mismo-modelo",
        "harness.persona.modelo-desconocido",
        "harness.persona.sin-conectar",
        "harness.persona.sin-instalar",
        "harness.persona.sin-modelos",
        "harness.persona.sin-perfil",
        "harness.persona.sincronizado",
        "harness.persona.ya-conectado",
    ]

    // MARK: Números

    /// Decimal con coma y sin ceros decorativos: 65,8 · 128.
    public static func decimal(
        _ valor: Double,
        fraccion: ClosedRange<Int> = 0...1,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        guard valor.isFinite else { return textoCatalogo("formato.sinDato", locale: locale) }
        return valor.formatted(.number.precision(.fractionLength(fraccion)).locale(locale))
    }

    /// Número sin límite adicional de decimales; conserva el estilo local de Foundation.
    public static func numero(_ valor: Double, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard valor.isFinite else { return textoCatalogo("formato.sinDato", locale: locale) }
        return valor.formatted(.number.locale(locale))
    }

    /// Memoria que ya viene en GiB: 65,8 GB · 128 GB.
    public static func gib(_ valor: Double, locale: Locale = IdiomaApp.localeActiva) -> String {
        "\(decimal(valor, locale: locale)) GB"
    }

    /// Sobrecarga de aridad uno para conservar su uso como transformador en `map`.
    public static func gib(_ valor: Double) -> String { gib(valor, locale: IdiomaApp.localeActiva) }

    /// Entero con agrupación según el idioma activo.
    public static func entero(_ valor: Int, locale: Locale = IdiomaApp.localeActiva) -> String {
        valor.formatted(.number.locale(locale))
    }

    public static func entero(_ valor: Int) -> String { entero(valor, locale: IdiomaApp.localeActiva) }

    /// Memoria en bytes: 512 MB · 65,8 GB.
    public static func memoria(_ bytes: Int64, locale: Locale = IdiomaApp.localeActiva) -> String {
        bytes.formatted(EstiloBytes(base: 1024, locale: locale))
    }

    /// Disco o descarga: 270 MB · 35,7 GB · 1,99 TB.
    public static func bytes(_ valor: Int, locale: Locale = IdiomaApp.localeActiva) -> String {
        bytes(Int64(valor), locale: locale)
    }

    public static func bytes(_ valor: Int) -> String { bytes(valor, locale: IdiomaApp.localeActiva) }

    /// Igual que `bytes(_:)`, pero para magnitudes `Int64` del backend.
    public static func bytes(_ valor: Int64, locale: Locale = IdiomaApp.localeActiva) -> String {
        valor.formatted(EstiloBytes(base: 1000, locale: locale))
    }

    public static func bytes(_ valor: Int64) -> String { bytes(valor, locale: IdiomaApp.localeActiva) }

    /// Un tamaño que puede no saberse: «Sin dato», nunca un cero.
    public static func bytes(siSeSabe valor: (some BinaryInteger)?) -> String {
        valor.map { bytes(Int64(clamping: $0)) } ?? textoCatalogo("formato.sinDato", locale: IdiomaApp.localeActiva)
    }

    /// Disco que el servicio publica o guarda en GiB (`libre_gib`, `limite_gib`).
    public static func bytes(gib: Double, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard gib.isFinite else { return textoCatalogo("formato.sinDato", locale: locale) }
        return bytes(Int64((gib * 1_073_741_824).rounded()), locale: locale)
    }

    /// 90,9 tok/s. Una cifra no finita o negativa no es una medida: «Sin dato».
    public static func tokS(_ valor: Double, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard valor.isFinite, valor >= 0 else { return textoCatalogo("formato.sinDato", locale: locale) }
        return "\(decimal(valor, locale: locale)) tok/s"
    }

    public static func tokS(_ valor: Double) -> String { tokS(valor, locale: IdiomaApp.localeActiva) }

    /// Segundos con la precisión que se pida.
    public static func segundos(
        _ valor: Double,
        decimales: ClosedRange<Int>,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        "\(decimal(valor, fraccion: decimales, locale: locale)) s"
    }

    /// Un tiempo como se dice: 0,08 s, 3,5 s, 18 s, 2 min y 5 s. Los decimales solo están donde se notan.
    public static func segundos(_ valor: Double, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard valor.isFinite, valor < 59.5 else { return duracion(valor.rounded(), locale: locale) }
        return segundos(valor, decimales: 0...(valor < 1 ? 2 : valor < 9.95 ? 1 : 0), locale: locale)
    }

    public static func segundos(_ valor: Double) -> String { segundos(valor, locale: IdiomaApp.localeActiva) }

    /// Duración legible con unidades localizadas; valores no finitos no se muestran como cero.
    public static func duracion(_ segundos: Double, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard segundos.isFinite else { return textoCatalogo("formato.sinDato", locale: locale) }
        return Duration.seconds(segundos).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
                .locale(locale)
        )
    }

    /// Código de tiempo de vídeo: usa punto decimal y cifras ASCII en cualquier idioma.
    public static func duracionTiempo(
        _ segundos: Double,
        locale _: Locale = Locale(identifier: "en_US_POSIX")
    ) -> String {
        guard segundos.isFinite else { return "00:00.00" }
        let total = max(0, segundos)
        let patron: Duration.TimeFormatStyle.Pattern = total >= 3600
            ? .hourMinuteSecond(padHourToLength: 1, fractionalSecondsLength: 2)
            : .minuteSecond(padMinuteToLength: 2, fractionalSecondsLength: 2)
        return Duration.seconds(total)
            .formatted(.time(pattern: patron).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// Recibe una fracción (0,125) y la representa como porcentaje (12,5 %).
    public static func porcentaje(
        _ fraccion: Double,
        decimales: ClosedRange<Int> = 0...1,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        guard fraccion.isFinite else { return textoCatalogo("formato.sinDato", locale: locale) }
        // FormatStyle puede redondear los empates de forma distinta a los
        // porcentajes ya visibles antes de la localización. Fijamos la regla
        // del producto antes de entregar el número al formato regional.
        let escala = pow(10.0, Double(decimales.upperBound))
        let porcentajeRedondeado = ((fraccion * 100 * escala).rounded(.toNearestOrAwayFromZero) / escala) / 100
        let formato = porcentajeRedondeado.formatted(.percent.precision(.fractionLength(decimales)).locale(locale))
        guard IdiomaApp.codigoCatalogo(for: locale) == "es" else { return formato }

        // Foundation no siempre conserva el espacio tipográfico de es entre la cifra y %.
        let numero = (porcentajeRedondeado * 100)
            .formatted(.number.precision(.fractionLength(decimales)).locale(locale))
        return "\(numero)\u{00A0}%"
    }

    /// Una cifra ya escrita con su signo: «67 %» en español y «67%» en inglés y chino.
    public static func porCiento(_ cifra: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        IdiomaApp.codigoCatalogo(for: locale) == "es" ? "\(cifra) %" : "\(cifra)%"
    }

    // MARK: Contexto

    /// Ventana de contexto en tokens: potencias de 1024 como «32K», «256K», «1M»;
    /// múltiplos de 1000 como «200K»; cualquier otro valor, con separador de miles.
    public static func contexto(_ tokens: Int, locale: Locale = IdiomaApp.localeActiva) -> String {
        if tokens >= 1_048_576, tokens % 1_048_576 == 0 { return "\(tokens / 1_048_576)M" }
        if tokens >= 1024, tokens % 1024 == 0 { return "\(tokens / 1024)K" }
        if tokens >= 1000, tokens % 1000 == 0 { return "\(tokens / 1000)K" }
        return entero(tokens, locale: locale)
    }

    public static func contexto(_ tokens: Int) -> String { contexto(tokens, locale: IdiomaApp.localeActiva) }

    /// El contexto con el que trabaja un modelo y, si admite más, cuánto: «512K de 1M».
    public static func contexto(_ tokens: Int, de maximo: Int?, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard let maximo, maximo > tokens else { return contexto(tokens, locale: locale) }
        return String(format: textoCatalogo("formato.contexto-de", locale: locale), locale: locale,
                      arguments: [contexto(tokens, locale: locale) as NSString, contexto(maximo, locale: locale) as NSString])
    }

    // MARK: Fechas

    /// El idioma de Brida con la región de macOS: de ella salen el orden de la fecha y si la hora
    /// va en 12 o en 24 horas. Un idioma que ya trae región («en_GB») la conserva.
    public static func localeDeFechas(_ locale: Locale, sistema: Locale = .autoupdatingCurrent) -> Locale {
        guard locale.region == nil, let region = sistema.region else { return locale }
        var piezas = Locale.Components(locale: locale)
        piezas.region = region
        piezas.hourCycle = Locale.Components(locale: sistema).hourCycle
        return Locale(components: piezas)
    }

    /// Fecha con el mes escrito y la hora: «15 ene 2027, 16:09», «Jan 15, 2027 at 4:09 PM».
    public static func fechaAbreviada(_ fecha: Date, locale: Locale = IdiomaApp.localeActiva) -> String {
        fecha.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: localeDeFechas(locale)))
    }

    /// «Cargado desde las 14:05» y, si no fue hoy, con su fecha.
    public static func cargadoDesde(_ fecha: Date, ahora: Date = Date(), locale: Locale = IdiomaApp.localeActiva) -> String {
        let hoy = Calendar.current.isDate(fecha, inSameDayAs: ahora)
        return String(format: textoCatalogo(hoy ? "formato.cargado-desde-hora" : "formato.cargado-desde-fecha", locale: locale),
                      locale: locale, arguments: [(hoy ? hora(fecha, locale: locale) : Self.fecha(fecha, locale: locale)) as NSString])
    }

    /// Fecha y hora compactas: español conserva el patrón de producto; el resto se localiza.
    public static func fecha(
        _ fecha: Date,
        locale: Locale = IdiomaApp.localeActiva,
        zonaHoraria: TimeZone = .current
    ) -> String {
        let calendario = Calendar(identifier: .gregorian)
        if IdiomaApp.codigoCatalogo(for: locale) == "es" {
            return fecha.formatted(.verbatim(
                "\(day: .twoDigits)/\(month: .twoDigits)/\(year: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                locale: locale,
                timeZone: zonaHoraria,
                calendar: calendario
            ))
        }

        let estilo = Date.FormatStyle(
            date: .numeric,
            time: .shortened,
            locale: localeDeFechas(locale),
            calendar: calendario,
            timeZone: zonaHoraria
        )
        return fecha.formatted(estilo)
    }

    public static func fecha(_ fecha: Date) -> String { Self.fecha(fecha, locale: IdiomaApp.localeActiva) }

    public static func hora(
        _ fecha: Date,
        locale: Locale = IdiomaApp.localeActiva,
        zonaHoraria: TimeZone = .current
    ) -> String {
        if IdiomaApp.codigoCatalogo(for: locale) == "es" {
            return fecha.formatted(.verbatim(
                "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                locale: locale,
                timeZone: zonaHoraria,
                calendar: Calendar(identifier: .gregorian)
            ))
        }

        let estilo = Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: localeDeFechas(locale),
            calendar: Calendar(identifier: .gregorian),
            timeZone: zonaHoraria
        )
        return fecha.formatted(estilo)
    }

    /// Fecha del backend en cualquiera de sus formas: ISO-8601, `yyyy-MM-dd HH:mm[:ss]`
    /// (hora local) o segundos desde 1970. `nil` si no se reconoce; nunca se inventa.
    public static func parsearFecha(_ texto: String?) -> Date? {
        guard let texto = texto?.trimmingCharacters(in: .whitespacesAndNewlines), !texto.isEmpty else {
            return nil
        }
        if let local = LectorFechas.local(texto), local >= MarcaFrescura.primeraMarcaAdmisible { return local }
        if let iso = MarcaFrescura.parsear(texto) { return iso }
        if let segundos = Double(texto), segundos > 1_000_000_000 {
            return Date(timeIntervalSince1970: segundos)
        }
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.timeZone = .current
        for patron in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            formato.dateFormat = patron
            // «15/12/26» también encaja aquí, como el año 15: una fecha ya escrita no se vuelve a leer.
            if let fecha = formato.date(from: texto), fecha >= MarcaFrescura.primeraMarcaAdmisible { return fecha }
        }
        return nil
    }

    /// Texto de fecha ya formateado; si no se entiende, el original o «sin fecha».
    public static func fecha(texto: String?, locale: Locale = IdiomaApp.localeActiva) -> String {
        guard let texto, !texto.isEmpty else { return textoCatalogo("formato.sinFecha", locale: locale) }
        guard let fecha = parsearFecha(texto) else { return texto }
        // Un día sin hora no enseña unas 00:00 que nadie apuntó.
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines).utf8
        if limpio.count == 10, limpio.dropFirst(4).first == UInt8(ascii: "-") { return dia(fecha, locale: locale) }
        return Self.fecha(fecha, locale: locale)
    }

    public static func dia(_ fecha: Date, locale: Locale = IdiomaApp.localeActiva) -> String {
        let calendario = Calendar(identifier: .gregorian)
        if IdiomaApp.codigoCatalogo(for: locale) == "es" {
            return fecha.formatted(.verbatim(
                "\(day: .twoDigits)/\(month: .twoDigits)/\(year: .twoDigits)",
                locale: locale, timeZone: .current, calendar: calendario
            ))
        }
        return fecha.formatted(Date.FormatStyle(
            date: .numeric, time: .omitted, locale: localeDeFechas(locale), calendar: calendario
        ))
    }

    /// Un mensaje del backend puede llevar dentro marcas ISO-8601 en UTC: cada una pasa a la
    /// hora local con el formato de la app y el resto del texto queda igual.
    public static func fechasLegibles(en texto: String, locale: Locale = IdiomaApp.localeActiva) -> String {
        texto.replacing(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?/) { marca in
            fecha(texto: String(marca.output), locale: locale)
        }
    }

    public static func fecha(texto: String?) -> String { fecha(texto: texto, locale: IdiomaApp.localeActiva) }

    // MARK: Plurales

    /// «1 archivo», «0 archivos», «1.200 archivos».
    public static func plural(
        _ cantidad: Int,
        _ singular: String,
        _ plural: String,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        let formato = cadenaCatalogo("conteo.formato", locale: locale)
        let cuenta = max(0, cantidad)
        let forma = cuenta == 1 ? singular : plural
        return String(format: formato, locale: locale,
                      arguments: [entero(cuenta, locale: locale) as NSString, forma as NSString])
    }

    /// Plural de «archivo» definido en el catálogo para cada idioma soportado.
    public static func archivos(_ cantidad: Int, locale: Locale = IdiomaApp.localeActiva) -> String {
        let cuenta = max(0, cantidad)
        let clave = cuenta == 1 ? "conteo.archivos.uno" : "conteo.archivos.otros"
        let reserva = cuenta == 1 ? "%@ archivo" : "%@ archivos"
        let formato = cadenaCatalogo(clave, reserva: reserva, locale: locale)
        return String(format: formato, locale: locale, arguments: [entero(cuenta, locale: locale) as NSString])
    }

    public static func archivos(_ cantidad: Int) -> String { archivos(cantidad, locale: IdiomaApp.localeActiva) }

    public static func textoCatalogo(
        _ clave: String,
        respaldo: String? = nil,
        locale: Locale = IdiomaApp.localeActiva
    ) -> String {
        cadenaCatalogo(clave, reserva: respaldo, locale: locale)
    }

    /// Frases completas seguidas. En chino el punto ya separa y no lleva espacio detrás.
    public static func unirFrases(_ frases: [String], locale: Locale = IdiomaApp.localeActiva) -> String {
        frases.joined(separator: IdiomaApp.codigoCatalogo(for: locale).hasPrefix("zh") ? "" : " ")
    }

    private static func cadenaCatalogo(_ clave: String, reserva: String? = nil, locale: Locale) -> String {
        TextosDeCatalogo.texto(clave, valor: reserva ?? clave, tabla: "Localizable", en: .module, locale: locale)
    }
}

/// B, KB, MB, GB y TB en la base que se pida. Delega la cifra a `FormatStyle`, que adapta los separadores al idioma activo.
private struct EstiloBytes: FormatStyle {
    typealias FormatInput = Int64
    typealias FormatOutput = String

    let base: Double
    let locale: Locale

    func format(_ bytes: Int64) -> String {
        var valor = Double(max(0, bytes))
        var unidad = 0
        // Lo que redondeado daría «1.000 MB» ya es «1 GB».
        while unidad < Self.unidades.count - 1, valor.rounded() >= base {
            valor /= base
            unidad += 1
        }
        let (nombre, decimales) = Self.unidades[unidad]
        return "\(FormatoNumeros.decimal(valor, fraccion: 0...decimales, locale: locale)) \(nombre)"
    }

    private static let unidades = [("B", 0), ("KB", 0), ("MB", 1), ("GB", 1), ("TB", 2)]
}
