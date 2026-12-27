"""Qué órdenes de la app alcanza el Asistente y por qué faltan las demás.

Toda orden que la app puede lanzar está en uno de tres sitios: la ejecuta una operación del catálogo,
espera en `PENDIENTES` o no se expone por lo que dice `EXCLUIDAS`. `derivas` señala cualquier otra
situación: una orden nueva sin clasificar, una pendiente que ya tiene operación, un duplicado o una
orden que la app dejó de lanzar. Una orden de `GEMELAS` hace lo mismo que otra y queda cubierta con ella.

Las formas se escriben como en `ORDENES_APP` y se comparan enteras: `retencion <v> mantener on` no
cubre `retencion <id> <campo> <valor>`, que admite más campos. Cuando es un campo de la entrada el que
decide qué hace la orden, la forma termina con él: `perfil-rendimiento --json-stdin accion=revertir`.

La barra de menús lanza las suyas, casi todas formas cortas de las de la app: `DE_LA_BARRA` dice qué operación hace lo
mismo y `derivas_barra` señala la que falte.

La app también hace cosas sin pasar por el backend. `SOLO_APP` clasifica cada archivo de Swift que escribe, borra,
mueve, lanza un programa o pide un permiso, y `derivas_app` señala el que falte: así ninguna acción de la app queda
fuera del Asistente sin que conste. Las preferencias las cruza `OrdenesAppTests` con el inventario de claves.
"""
from __future__ import annotations

import re
from typing import Iterable, Mapping

from .contrato import Operacion

Forma = tuple[str, ...]

PENDIENTES: dict[str, str] = {}

# Los huecos y los campos de la entrada cuyos valores son órdenes distintas: cada una se cubre por separado.
VALORES: dict[str, str] = {
    "gestion <operación> --json-stdin": "tamano inventario impacto eliminar respaldar restaurar mover verificar",
    "gestion impacto --json-stdin operacion=<operación>": "eliminar respaldar restaurar mover",
    "gestion eliminar --json-stdin modo=<modo>": "papelera definitivo",
    "perfil-rendimiento --json-stdin accion=<acción>": "aplicar revertir deshacer excluir incluir",
    "aceleracion-applesilicon preparar --json-stdin accion=<acción>": "activar desactivar",
    "aceleracion-applesilicon aplicar --json-stdin accion=<acción>": "activar desactivar",
    "actualizaciones-elemento preparar --json-stdin accion=<acción>": "actualizar revertir activar desactivar",
    "actualizaciones-elemento aplicar --json-stdin accion=<acción>": "actualizar revertir activar desactivar",
    "servidor-motor confirmar --json-stdin accion=<acción>": "arrancar parar reiniciar",
    "mac-control actuar --json-stdin accion=<acción>": "pulsar escribir elegir tecla desplazar",
    "unificada arranque --json-stdin accion=<acción>": "preparar confirmar",
    "identificar importar --json-stdin accion=<acción>": "enlazar mover copiar",
    "modelo-probar --json-stdin accion=<acción>": "probar benchmark",
    "texto-estudio --json-stdin accion=<acción>": "estado encender generar",
    "busqueda-web --json-stdin operacion=<operación>": "estado ajustar buscar comprobar leer",
    "mejora-prompt --json-stdin operacion=<operación>":
        "mejorar traducir_ingles modelo_estado preparar_modelo describir_modelo",
    "explorar --json-stdin operacion=<operación>": "buscar ficha archivos enums por_hash encaje",
    "asistir --json-stdin tarea=<tarea>": "diagnosticar mapa_razonamiento muestreo_ficha",
    "voz-servicio elegir --json-stdin uso=<uso>": "tts dictado",
    "imagenes-similares --json-stdin ambitos=<ámbito>": "generaciones catalogo",
}

GEMELAS: dict[str, str] = {
    "diagnosticar <problema> --json": "diagnosticar --json",
    "sistema motores --json": "motores --json",
    "sistema harnesses --json": "harnesses --json",
    "sistema actividad --json": "actividad --json",
    "sistema cuentas": "cuentas",
    "uso --json": "uso --json --dias <días>",
    "ejecutar-plan <id> --json": "plan ejecutar <id> --json",
    "puertos rango auto --json": "puertos rango <inicio> <fin> --json",
    # Las que solo describen lo que haría la otra, y las que atiende el registro común de trabajos.
    "modelo cancelar-descarga <id> --json": "cancelar-descarga <id>",
    "modelo descargar <id> --json": "modelo liberar <id> --json",
    "gestion verificar --json-stdin": "trabajo iniciar --json-stdin",
    # Lo que espera memoria en el Estudio sigue en cuanto se apaga ese modelo.
    "generar sitio --json-stdin": "modelo liberar <id> --json-stdin",
    "motor-instalar estado <id> --json": "trabajo estado <id> --json",
    "motor-instalar cancelar <id> --json": "trabajo cancelar <id> --json",
}

EXCLUIDAS: dict[str, str] = {
    "Un paso de harness_abrir: solo deja OMP listo, y la app lo pide justo antes de abrirlo.": """
        base preparar <v> --json
    """,
    "Las claves de firma acreditan que decide una persona: el Asistente no puede tocar lo que lo limita.": """
        firma estado --json
        firma registrar --json-stdin
        firma pruebas registrar --json-stdin
        firma operador registrar --json-stdin
        firma operador revocar --json-stdin
    """,
    "Maneja las credenciales de una cuenta, que nunca pasan por un modelo.": """
        cuenta vincular --json-stdin
        cuenta desvincular <proveedor> --json
    """,
    "Copia la clave de la red local, que nunca pasa por un modelo.": """
        red-local clave
    """,
    "Aceptar una licencia es un acto legal de la persona; el Asistente solo abre la página.": """
        licencia-modelo aceptar <repo> --json-stdin
        autoaprovision confirmar --json-stdin
        autoaprovision plan --json --capacidades <capacidades> --rechazadas <licencias>
        autoaprovision plan --json --capacidades <capacidades> --rechazadas <licencias> --ligeras <capacidades>
    """,
    "La app pinta la lista y el resultado enteros; el Asistente los lee resumidos con «modelo-ejecucion ver».": """
        modelo-ejecucion listar --json
        modelo-ejecucion estado <id> --json
    """,
    "Dar el control de otras apps lo decide la persona en Ajustes, con los permisos de macOS a la vista.": """
        mac-control instalar --json
    """,
    "Apaga el servidor que responde al propio Asistente, que ya no podría volver a encenderlo: se hace en Ajustes.": """
        agentes retirar --json
        agentes retirar --confirmado --json
    """,
    "Un modelo solo ejecuta su propio código si una persona lo ha revisado y lo autoriza.": """
        modelo-ejecucion autorizar --json-stdin
        modelo-ejecucion revocar --json-stdin
    """,
    "Lo que sale a Internet lo enciende y lo apaga la persona, en el cuadro del chat.": """
        busqueda-web --json-stdin operacion=ajustar
    """,
    "Se elige en la misma pantalla en la que la persona ve los tamaños y da su sí.": """
        autoaprovision plan --json --capacidades <capacidades> --ligeras <capacidades>
    """,
    "Pertenece a la bienvenida, antes de que exista una conversación con el Asistente.": """
        primera-ejecucion detectar --json-stdin
        primera-ejecucion guardar --json-stdin
    """,
    "Brida las lanza sola: al abrirse, cada poco desde la barra y cuando la persona prepara la desinstalación.": """
        agentes asegurar --json
        agentes reponer --json
        agentes desinstalar --json
        agentes desinstalar --confirmado --json
    """,
    "Señal interna con la que la app avisa de que una ventana se abre o está ociosa.": """
        autoaprovision seguir --json
        autoaprovision disparar --motivo <motivo> --ventana <id> --ocioso <valor> --json
        autoaprovision observar --desde <n> --json
    """,
    "Las listas de bloqueo del navegador las compila y activa WebKit dentro de la app.": """
        listas-bloqueo estado --json
        listas-bloqueo actualizar --json
        listas-bloqueo activar <id> <versión> --compilada <identificador> --json
    """,
    "A la Papelera de macOS los lleva la app, entre las dos fases de la orden; el Asistente borra con aprobación.": """
        gestion eliminar --json-stdin modo=papelera
    """,
    "Encarga a otro modelo leer una ficha o una plantilla y resumirla: eso lo hace el propio Asistente.": """
        mejora-prompt --json-stdin operacion=describir_modelo
        asistir --json-stdin tarea=mapa_razonamiento
        asistir --json-stdin tarea=muestreo_ficha
    """,
    "Rellena los menús de una pantalla; el Asistente ya consulta los modelos y busca en el catálogo.": """
        texto-estudio --json-stdin accion=estado
        texto-estudio --json-stdin accion=encender
        explorar --json-stdin operacion=enums
    """,
    "Da solo los ids que la app enlaza con sus tarjetas; el Asistente busca igual, y con lo escrito, con «x_guardados_ver».": """
        x-guardados buscar --json-stdin
    """,
    "Qué se busca en Internet y qué se descarta lo decide la persona en la sección X; el Asistente lee lo encontrado con «x_descubrir_ver».": """
        x-descubrir refrescar --json-stdin
        x-descubrir decidir --json-stdin
    """,
    "Compara miniaturas de Civitai por la clave de su caché, que solo la app enlaza con una tarjeta.": """
        imagenes-similares --json-stdin ambitos=catalogo
    """,
    "La orden la admite, pero ninguna pantalla de la app la pide.": """
        explorar --json-stdin operacion=archivos
        explorar --json-stdin operacion=por_hash
        mejora-prompt --json-stdin operacion=modelo_estado
        mejora-prompt --json-stdin operacion=preparar_modelo
    """,
}

# Las órdenes de la barra que no lanza ninguna operación con esa forma, por la operación que hace lo mismo.
DE_LA_BARRA: dict[str, str] = {
    "activar <repo>": "modelo_activar",
    "avisos descartar <id>": "aviso_resolver",
    "avisos recargar <id>": "aviso_resolver",
    "avisos reintentar <id>": "aviso_resolver",
    "base preparar omp --json": "harness_abrir",
    "cargar <id>": "modelo_cargar",
    "cargar <id> --apagando": "modelo_cargar",
    "contexto <id> <n>": "modelo_ajustar",
    "descargar <v> --json-stdin": "modelo_liberar",
    "descargar-modelo": "modelo_descargar",
    "descargar-modelo <repo>": "modelo_descargar",
    "imponer <id> <valor>": "razonamiento_imponer",
    "motor <id> <motor>": "modelo_ajustar",
    "probar-pendientes": "modelos_pendientes_probar",
    "razonamiento <id> <nivel>": "modelo_ajustar",
    "reparar": "problema_reparar",
    "retencion <id> mantener <valor>": "modelo_mantener",
    "servidor-motor preparar reiniciar <instancia> --json": "servidor_cambiar",
    "trabajo pausar <id> --json": "descarga_pausar",
    "trabajo reanudar <id> --json": "descarga_pausar",
}
# Y las que no se exponen: manejan credenciales o solo ordenan la propia lista de la barra.
# Las de `brew` son de la utilidad que pone al día las apps del Mac: la persona ve qué cambia y pulsa ella.
SOLO_BARRA = """
    --cache --cask <v>
    avisos depurar --json
    cuenta desvincular <proveedor> --json
    cuenta vincular <proveedor>
    fetch --cask <v>
    info --json=v2 <v>
    outdated --json=v2
    tap
    upgrade --dry-run <v>
"""

# Lo que delata que un archivo de la app actúa por su cuenta sobre el Mac.
EFECTO_APP = re.compile(
    r"\bProcess\(\)|\b(?:removeItem|trashItem|recycle|moveItem|replaceItemAt|copyItem)\(|\.write\(to:"
    r"|SecItem(?:Add|Update|Delete)\(|SMAppService|AXIsProcessTrustedWithOptions|requestAuthorization"
    r"|\.deshacer\(harnessID")

# Los archivos de la app que hacen lo mismo que una operación, por la operación o las operaciones que lo hacen.
CON_OPERACION: dict[str, str] = {
    "harness_conectar harness_modelo harness_desconectar": """
        VistaConectarHarnesses ConexionesHarness AlmacenPerfilesHarness ConfiguracionReversibleArchivo
        ConfiguracionReversibleJSONC
    """,
    "x_guardados_ver x_categoria_guardar x_guardado_anotar": "CategoriasX",
    "personal_ver personal_favorito": "AlmacenFavoritos",
    "personal_ver personal_alias": "AlmacenAliasModelos",
    "personal_ver personal_proyecto personal_proyecto_contenido": "AlmacenProyectos",
    "personal_ver personal_estilo": "RepositorioEstilosEstudio",
    "personal_ver personal_glosario": "RepositorioGlosarioPrompt",
    "personal_ver personal_prompt": "BibliotecaPromptsChatVLM",
    "personal_ver personal_recordar personal_recuerdo": "MemoriaPersonasAsistente",
    "harness_abrir": """
        AperturaPrograma TerminalTern PreparadorOmp EntornoTerminal
    """,
}

SOLO_APP: dict[str, str] = {
    "Instala el programa de otro fabricante con su propio instalador: lo decide la persona en Programas.": """
        InstaladorHarness
    """,
    "Lleva los modelos a la Papelera de macOS, de donde se recuperan: modelo_borrar explica cómo llegar.": """
        AlmacenGestion
    """,
    "Una ventana para probar el terminal, que no va en la app que se publica.": """
        GuionTerminal
    """,
    "Permisos de macOS y llavero: los concede la persona, y las claves limitan al propio Asistente.": """
        NotificacionesBridaCentro ServicioPermisosBrida FirmaBrida DecisionEd25519 ConfirmadorAccionAsistente
        ProvisionadorGestorOperador
    """,
    "Cambia la propia Brida y la reinicia, con lo que cortaría la conversación que lo pide.": """
        ActualizacionBrida DescargaReanudable ProveedorAppcastGitHub PromotorVersionBrida RegistroActualizacionBrida
        RelevoBrida TemporalesActualizacion TurnoActualizacion RestablecimientoBrida ArranqueBarraBrida
    """,
    "Copia, restaura o muda los datos de la persona a la carpeta que ella elige en Ajustes › Copia.": """
        RepositorioRespaldoBrida CopiaSelectivaBrida RespaldoCompletoBrida
    """,
    "Aplica el disco elegido en Ajustes; el Asistente lo cambia con las operaciones de almacenamiento.": """
        CompromisoAlmacenamiento MigracionAlmacenamiento
    """,
    "Anotaciones de una ficha: lo oculto en Recomendados y de qué página salió un archivo copiado a mano.": """
        EstadoLocalRecomendados FichasVinculadas
    """,
    "Abre el objeto 3D en el programa que la persona elige de su Mac; Brida no toca lo que haga con él allí.": """
        PiezasEstudio3D
    """,
    "Trae a la Galería una copia de lo que la persona elige en el panel de macOS; el original no cambia.": """
        ImportacionGaleria
    """,
    "Habla con las voces de macOS, que solo maneja la app: el Asistente genera voz con los modelos instalados.": """
        VozDelMac
    """,
    "Las conversaciones y los borradores de la persona: el Asistente solo trabaja con la que tiene abierta.": """
        ConversacionesVLM AlmacenBorradoresMensaje AlmacenChatVLM BorradoresConversacionVLM PegadoChatVLM
    """,
    "Los comentarios que la persona escribe al revisar los cambios de un agente: se los manda ella desde Trabajar.": """
        ComentariosRevision
    """,
    "Guarda una copia donde la persona elige en el panel de macOS; el original no cambia.": """
        AlmacenInspectorComfyUI ExportacionUso GuardadoDiagnosticoSalud VistaActividad+Registro VistaEditorAtajos
        VistaEstudioVoz+Resultado VistaProyectos VistaHistorialChatVLM ExportacionBenchmark TarjetaBenchmarkCompositor
        ExportacionLoteGaleria VistaPiezas3D+Resultado ModeloX
    """,
    "Edita a mano una imagen, un vídeo o una máscara mirando el resultado, y siempre en un archivo nuevo.": """
        EditorRapidoImagen SesionExportacionVideo VideoGaleriaModelo ContinuarVideoGaleria MascaraEstudio
        ArchivosGeneracion EnsambladorVideoFFmpeg ExportadorVideoFFmpeg GeneracionSuavizada InterpoladorVideo
    """,
    "Prepara o recoge los archivos de una generación del Estudio, que el Asistente pide con sus operaciones.": """
        AlmacenEstudio+Imagen AlmacenEstudio+Musica AlmacenEstudioVoz AlmacenVozTiempoReal AlmacenEstudio3D
        AlmacenRecuperacionEstudio RepositorioColaEstudio
    """,
    "Copia a un lugar temporal lo que la persona suelta en la ventana para identificarlo.": """
        EntradaModelos+Vista
    """,
    "Funcionamiento interno: cachés, sesiones del chat, widget y lo que la app comparte con sus extensiones.": """
        InstantaneaSQLite EstadoWidgetBrida BuzonCompartirX BuzonLecturasX PistaSesionX ArchivoVistaAbierta
        AgenteOmpAislado ArranqueHarnessChat TransporteSesionHarness SesionHerramientasChatVLM ProcedenciaTextos
        AsistentePrimeraEjecucion ResolvedorEjecutables AlmacenBrida HerramientasTrabajar
    """,
    "Solo mira: detecta un harness o comprueba que responde, sin cambiar nada.": """
        DetectorHarnesses ServicioPruebaUnificadaHarness
    """,
    "Herramientas de desarrollo: capturas, medidas y la ayuda que se genera al empaquetar.": """
        AlmacenApp+Reparacion AppEntry ArgumentosCaptura FPSPerfil GeneradorAyudaBrida HazBordeTramado MedicionCPUEfectos RecorridoFluidez
        MedidorTecladoBrida Medicion RenderSinPantallaSalida SemillaCapturaVolumen SemillaTareas VisorSplatMetal VolcadoInventario
    """,
    "Abrir la barra al iniciar sesión lo decide la persona en Ajustes › Tareas: macOS guarda el elemento de inicio o un agente de launchd.": """
        InicioBarra
    """,
    "Enseña el panel de elementos de inicio de macOS para que la persona permita que la barra se abra al entrar.": """
        VistaAjustes+Tareas
    """,
}


def normal(forma: Iterable[str]) -> Forma:
    """Una forma con sus huecos sin nombre, para comparar las de la tabla, Swift y el catálogo."""
    return tuple("<v>" if token.startswith("<") and token.endswith(">") else token for token in forma)


def _clasificadas(listas: Mapping[str, str]) -> list[tuple[str, Forma]]:
    return [(motivo, normal(linea.split())) for motivo, formas in listas.items()
            for linea in formas.splitlines() if linea.strip()]


def _repartida(orden: str, lista: str) -> tuple[Forma, str, set[Forma]]:
    """La orden que se reparte por valores, el campo de su entrada que los lleva, si es uno, y las que salen."""
    *resto, ultimo = orden.split()
    campo, en_la_entrada, _ = ultimo.partition("=<")
    if en_la_entrada:
        forma = normal(resto)
        return forma, campo, {(*forma, f"{campo}={valor}") for valor in lista.split()}
    forma = normal((*resto, ultimo))
    return forma, "", {tuple(valor if token == "<v>" else token for token in forma) for valor in lista.split()}


def derivas(ordenes_app: Iterable[Iterable[str]], catalogo: Iterable[Operacion], *,
            pendientes: Mapping[str, str] = PENDIENTES, excluidas: Mapping[str, str] = EXCLUIDAS,
            gemelas: Mapping[str, str] = GEMELAS, valores: Mapping[str, str] = VALORES) -> list[str]:
    """Las órdenes de la app mal clasificadas; una lista vacía es una cobertura completa y al día."""
    catalogo, fallos = tuple(catalogo), []
    lanzables = {normal(forma) for forma in ordenes_app}
    cubiertas = {forma[1:]: operacion.id for operacion in catalogo for forma in operacion.formas()}
    for orden, lista in valores.items():
        general, campo, concretas = _repartida(orden, lista)
        if general not in lanzables:
            fallos.append(f"«{orden}» ya no la lanza la app: quita sus valores")
            continue
        lanzables = lanzables - {general} | concretas
        if campo:
            cubiertas |= {forma[1:]: operacion.id for operacion in catalogo for forma in operacion.formas_con(campo)}
    vistas: set[Forma] = set()
    for orden, gemela in ((normal(una.split()), normal(otra.split())) for una, otra in gemelas.items()):
        if ajenas := {orden, gemela} - lanzables:
            fallos.extend(f"«{' '.join(forma)}» ya no la lanza la app: quítala de las gemelas" for forma in ajenas)
        elif gemela in cubiertas:
            cubiertas[orden] = cubiertas[gemela]
    for motivo, forma in _clasificadas(pendientes) + _clasificadas(excluidas):
        orden = " ".join(forma)
        if len(motivo.split()) < 4:
            fallos.append(f"«{orden}» no explica por qué falta")
        if forma in vistas:
            fallos.append(f"«{orden}» está clasificada dos veces")
        vistas.add(forma)
        if forma in cubiertas:
            fallos.append(f"«{orden}» ya la cubre {cubiertas[forma]}: quítala de la lista")
        elif forma not in lanzables:
            fallos.append(f"«{orden}» ya no la lanza la app: quítala de la lista")
    for forma in sorted(lanzables - vistas - set(cubiertas)):
        fallos.append(f"«{' '.join(forma)}» no tiene operación ni figura como pendiente o excluida")
    return fallos


def derivas_barra(ordenes_barra: Iterable[Iterable[str]], catalogo: Iterable[Operacion], *,
                  de_la_barra: Mapping[str, str] = DE_LA_BARRA, solo_barra: str = SOLO_BARRA) -> list[str]:
    """Las órdenes de la barra de menús que el Asistente no alcanza y no constan, o constan mal."""
    catalogo, lanzadas = tuple(catalogo), {normal(forma) for forma in ordenes_barra}
    ids = {operacion.id for operacion in catalogo}
    cubiertas = {forma[1:] for operacion in catalogo for forma in operacion.formas()}
    anotadas = {normal(orden.split()): id_ for orden, id_ in de_la_barra.items()}
    fuera = {normal(linea.split()) for linea in solo_barra.splitlines() if linea.strip()}
    fallos = [f"«{id_}» no es una operación del catálogo" for id_ in anotadas.values() if id_ not in ids]
    fallos += [f"«{' '.join(forma)}» ya no la lanza la barra: quítala de la lista"
               for forma in sorted((set(anotadas) | fuera) - lanzadas)]
    return fallos + [f"«{' '.join(forma)}» la lanza la barra y no tiene operación"
                     for forma in sorted(lanzadas - cubiertas - set(anotadas) - fuera)]


def derivas_app(con_efecto: Iterable[str], catalogo: Iterable[Operacion], *,
                con_operacion: Mapping[str, str] = CON_OPERACION, solo_app: Mapping[str, str] = SOLO_APP) -> list[str]:
    """Los archivos de la app que actúan sin el backend y no constan, o constan mal; sin extensión."""
    con_efecto, ids, vistos = set(con_efecto), {operacion.id for operacion in catalogo}, set()
    fallos = [f"«{id_}» no es una operación del catálogo" for lista in con_operacion for id_ in lista.split()
              if id_ not in ids]
    for archivo in (nombre for lista in (*con_operacion.values(), *solo_app.values()) for nombre in lista.split()):
        if archivo in vistos:
            fallos.append(f"«{archivo}» está clasificado dos veces")
        elif archivo not in con_efecto:
            fallos.append(f"«{archivo}» ya no actúa por su cuenta: quítalo de la lista")
        vistos.add(archivo)
    return fallos + [f"«{archivo}» actúa sin el backend: dale una operación o di por qué no la tiene"
                     for archivo in sorted(con_efecto - vistos)]
