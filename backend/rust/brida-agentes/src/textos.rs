//! Las frases de los fallos, en los tres idiomas de Brida.
//!
//! La app pone las suyas a partir del código. Estas son para quien usa la consola y para el agente.

use serde_json::Value;

use crate::fallo::Fallo;

/// Código, español, inglés y chino simplificado. Lo que va entre llaves es un dato del fallo.
const FRASES: [(&str, &str, &str, &str); 103] = [
    (
        "carpeta_cambiada",
        "«{ruta}» ya no es la misma carpeta: su repositorio ha cambiado. Crea una copia nueva.",
        "“{ruta}” is no longer the same folder: its repository has changed. Create a new copy.",
        "“{ruta}”已不是原来的文件夹：其仓库已更改。请新建一个副本。",
    ),
    (
        "carpeta_en_uso",
        "Mientras se preparaba, alguien ha confirmado o ha cambiado de rama en «{ruta}». Vuelve a intentarlo.",
        "While this was being prepared, someone committed or switched branches in “{ruta}”. Try again.",
        "准备期间，“{ruta}”中有新的提交或切换了分支。请重试。",
    ),
    (
        "con_filtros",
        "«{ruta}» guarda archivos con LFS u otro programa de git, y en una copia no estarían enteros. Puedes trabajar en la carpeta.",
        "“{ruta}” stores files with LFS or another git filter, so a copy would not have them whole. You can work in the folder itself.",
        "“{ruta}”使用 LFS 或其他 git 过滤器存储文件，副本中的文件将不完整。您可以直接在该文件夹中工作。",
    ),
    (
        "con_submodulos",
        "«{ruta}» tiene otros repositorios dentro (submódulos), y no estarían en la copia. Puedes trabajar en la carpeta.",
        "“{ruta}” contains other repositories (submodules) that would be missing from a copy. You can work in the folder itself.",
        "“{ruta}”包含其他仓库（子模块），副本中不会有它们。您可以直接在该文件夹中工作。",
    ),
    (
        "copia_cambiada",
        "La carpeta de esta copia ya no está en su sitio, o es un enlace a otra. Descártala y recupérala para volver a su último guardado.",
        "This copy’s folder is no longer in place, or it is a link to another one. Discard and restore it to go back to its last save.",
        "此副本的文件夹已不在原处，或是指向其他文件夹的链接。请放弃后再恢复，以回到最近的存档。",
    ),
    (
        "copia_sin_acabar",
        "Preparar su copia lleva dos horas sin acabar.",
        "Preparing its copy has taken two hours without finishing.",
        "准备其副本已耗时两小时仍未完成。",
    ),
    (
        "del_sistema",
        "«{ruta}» es de macOS o de Brida: ahí no se puede trabajar.",
        "“{ruta}” belongs to macOS or Brida: you can’t work there.",
        "“{ruta}”属于 macOS 或 Brida，无法在其中工作。",
    ),
    (
        "demasiado",
        "«{ruta}» es demasiado: elige una carpeta de dentro.",
        "“{ruta}” is too much: choose a folder inside it.",
        "“{ruta}”范围太大：请选择其中的一个文件夹。",
    ),
    (
        "demasiado_grande",
        "Hay demasiado que guardar en «{ruta}»: el tope son 2 GB o 50.000 archivos nuevos.",
        "There is too much to save in “{ruta}”: the limit is 2 GB or 50,000 new files.",
        "“{ruta}”中需要保存的内容过多：上限为 2 GB 或 50,000 个新文件。",
    ),
    (
        "demasiados_dentro",
        "En «{ruta}» hay demasiados repositorios, uno dentro de otro.",
        "“{ruta}” has too many repositories nested inside each other.",
        "“{ruta}”中的仓库嵌套层数过多。",
    ),
    (
        "descartada",
        "Esta copia está descartada. Recupérala para seguir con ella.",
        "This copy was discarded. Restore it to continue.",
        "此副本已放弃。请先恢复再继续。",
    ),
    (
        "en_uso",
        "Hay un programa trabajando en esta copia. Ciérralo antes.",
        "A program is working in this copy. Close it first.",
        "有程序正在此副本中工作。请先将其关闭。",
    ),
    (
        "git_antiguo",
        "El git de este Mac es el {version}, y hace falta el 2.40 o posterior.",
        "This Mac has git {version}, and 2.40 or later is needed.",
        "此 Mac 上的 git 版本为 {version}，需要 2.40 或更高版本。",
    ),
    (
        "git_ocupado",
        "Otro programa está usando el git de «{ruta}». Espera a que acabe y vuelve a intentarlo. Si no hay ninguno, borra su archivo «index.lock».",
        "Another program is using the git repository in “{ruta}”. Wait for it to finish and try again. If there is none, delete its “index.lock” file.",
        "另一个程序正在使用“{ruta}”的 git 仓库。请等待其完成后重试。如果没有这样的程序，请删除其“index.lock”文件。",
    ),
    (
        "guardado_sin_acabar",
        "No se ha llegado a guardar cómo ha quedado su trabajo.",
        "How its work ended up was never saved.",
        "未能保存其工作的最终状态。",
    ),
    (
        "historial_prestado",
        "El repositorio de «{ruta}» toma parte de su historial de otro repositorio, y en una copia no estaría entero. Puedes trabajar en la carpeta, o traerlo antes con «git repack -a -d».",
        "The repository in “{ruta}” borrows part of its history from another one, so a copy would not have it whole. You can work in the folder itself, or bring it in first with “git repack -a -d”.",
        "“{ruta}”的仓库从另一个仓库借用了部分历史记录，副本中的历史将不完整。您可以直接在该文件夹中工作，或先用“git repack -a -d”将其并入。",
    ),
    (
        "historial_sin_bajar",
        "«{ruta}» no tiene todo su historial en este Mac (se clonó con «--filter»), y una copia no podría pedir lo que falta. Puedes trabajar en la carpeta.",
        "“{ruta}” doesn’t have its whole history on this Mac (it was cloned with “--filter”), and a copy couldn’t fetch the rest. You can work in the folder itself.",
        "“{ruta}”的历史记录未完整存于此 Mac（克隆时使用了“--filter”），副本无法获取缺失的部分。您可以直接在该文件夹中工作。",
    ),
    (
        "ignorados_fuera",
        "El repositorio de «{ruta}» dice qué ignorar en «{archivo}», y Brida no lee ese archivo. Ponlo en tus ajustes generales de git o en el «.gitignore».",
        "The repository in “{ruta}” keeps its ignore list in “{archivo}”, and Brida doesn’t read that file. Move it to your global git settings or to “.gitignore”.",
        "“{ruta}”的仓库将忽略列表放在“{archivo}”中，Brida 不会读取该文件。请将其移到您的全局 git 设置或“.gitignore”中。",
    ),
    (
        "interno",
        "Algo ha fallado: {que}",
        "Something went wrong: {que}",
        "出现错误：{que}",
    ),
    (
        "nada_que_deshacer",
        "No hay nada que deshacer: esta copia no se ha llevado a la carpeta, o ya se deshizo.",
        "There is nothing to undo: this copy hasn’t been brought to the folder, or it was already undone.",
        "没有可撤销的内容：此副本尚未应用到文件夹，或已撤销。",
    ),
    (
        "no_empieza",
        "Lleva doce horas sin poder empezar, sin que ninguna otra tarea se lo impida. {motivo}",
        "It has been unable to start for twelve hours, with no other task in the way. {motivo}",
        "它已十二小时无法开始，且没有其他任务阻碍。{motivo}",
    ),
    (
        "no_es_carpeta",
        "«{ruta}» no es una carpeta.",
        "“{ruta}” is not a folder.",
        "“{ruta}”不是文件夹。",
    ),
    (
        "no_esta",
        "No se encuentra «{ruta}».",
        "“{ruta}” can’t be found.",
        "找不到“{ruta}”。",
    ),
    (
        "no_ha_cambiado",
        "«{ruta}» no ha cambiado.",
        "“{ruta}” has not changed.",
        "“{ruta}”没有更改。",
    ),
    (
        "no_hay_copia",
        "No hay ninguna copia con el identificador «{id}».",
        "There is no copy with the identifier “{id}”.",
        "没有标识符为“{id}”的副本。",
    ),
    (
        "no_hay_guardado",
        "Esta copia no tiene el guardado {n}.",
        "This copy has no save number {n}.",
        "此副本没有编号为 {n} 的存档。",
    ),
    (
        "no_se_pudo_confirmar",
        "Los archivos están en «{ruta}», pero no se han podido confirmar.",
        "The files are in “{ruta}”, but they could not be committed.",
        "文件已在“{ruta}”中，但无法提交。",
    ),
    (
        "no_se_puede_leer",
        "No se puede leer «{ruta}», así que el guardado no estaría completo. Revisa sus permisos.",
        "“{ruta}” can’t be read, so the save would be incomplete. Check its permissions.",
        "无法读取“{ruta}”，因此存档将不完整。请检查其权限。",
    ),
    (
        "nombre_imposible",
        "El nombre de «{ruta}» no se puede guardar.",
        "The name “{ruta}” can’t be saved.",
        "无法保存名称“{ruta}”。",
    ),
    (
        "nombres_iguales",
        "«{ruta}» y «{otra}» solo se distinguen en las mayúsculas o las tildes, y en una copia uno taparía al otro. Cámbiale el nombre a uno, o trabaja en la carpeta.",
        "“{ruta}” and “{otra}” differ only in capital letters or accents, and in a copy one would replace the other. Rename one of them, or work in the folder itself.",
        "“{ruta}”和“{otra}”仅大小写或重音符号不同，在副本中会互相覆盖。请重命名其中一个，或直接在该文件夹中工作。",
    ),
    (
        "parada_colgada",
        "Llevaba dos horas sin hacer nada, también después de abrirla otra vez.",
        "It had done nothing for two hours, even after being opened again.",
        "它已两小时没有任何活动，重新打开后也是如此。",
    ),
    (
        "parada_no_acaba",
        "Llevaba un día entero trabajando sin acabar.",
        "It had been working for a whole day without finishing.",
        "它已连续工作一整天仍未完成。",
    ),
    (
        "registro_danado",
        "Los datos de esta copia no se entienden. Sus archivos siguen en su sitio.",
        "The data of this copy can’t be read. Its files are still in place.",
        "无法识别此副本的数据。其文件仍在原处。",
    ),
    (
        "registro_mas_nuevo",
        "Esta copia la hizo una versión más nueva de Brida. Actualiza para abrirla.",
        "This copy was made by a newer version of Brida. Update to open it.",
        "此副本由较新版本的 Brida 创建。请更新后再打开。",
    ),
    (
        "repaso_con_otro",
        "No se ha podido usar «{modelo}», el que elegiste.",
        "“{modelo}”, the one you chose, could not be used.",
        "无法使用你选择的“{modelo}”。",
    ),
    (
        "repaso_sin_acabar",
        "Lleva cuatro horas sin acabar y se ha dejado.",
        "It ran for four hours without finishing and was dropped.",
        "已运行四小时仍未完成，现已放弃。",
    ),
    (
        "repaso_sin_sitio",
        "En cuatro horas no ha habido sitio para hacerlo.",
        "There was no room to do it in four hours.",
        "四小时内一直没有空间执行。",
    ),
    (
        "repositorio_sin_guardar",
        "No se ha podido guardar lo que hay en «{ruta}», que es otro repositorio.",
        "The contents of “{ruta}”, which is another repository, could not be saved.",
        "无法保存“{ruta}”中的内容，它是另一个仓库。",
    ),
    (
        "ruta_no_absoluta",
        "«{ruta}» tiene que ser una ruta completa, desde la raíz.",
        "“{ruta}” must be a full path, from the root.",
        "“{ruta}”必须是从根目录开始的完整路径。",
    ),
    (
        "sin_descartar",
        "Descarta la copia antes de borrarla del todo.",
        "Discard the copy before deleting it for good.",
        "请先放弃此副本，然后再彻底删除。",
    ),
    (
        "sin_git",
        "En este Mac no hay git. Se instala con las herramientas de Apple.",
        "This Mac has no git. It comes with Apple’s developer tools.",
        "此 Mac 上没有 git。安装 Apple 开发者工具即可获得。",
    ),
    (
        "sin_permiso",
        "Brida no puede entrar en «{ruta}». Dale acceso en Ajustes del Sistema, Privacidad y seguridad.",
        "Brida can’t open “{ruta}”. Allow it in System Settings, Privacy & Security.",
        "Brida 无法访问“{ruta}”。请在“系统设置”的“隐私与安全性”中允许访问。",
    ),
    (
        "sin_sitio",
        "No hay sitio en el disco. Libera espacio y vuelve a intentarlo.",
        "There is not enough space on the disk. Free some up and try again.",
        "磁盘空间不足。请释放空间后重试。",
    ),
    (
        "solo_lectura",
        "En «{ruta}» no se puede escribir.",
        "“{ruta}” is read-only.",
        "“{ruta}”为只读。",
    ),
    (
        "tarda_demasiado",
        "El disco tarda demasiado en contestar.",
        "The disk is taking too long to respond.",
        "磁盘响应时间过长。",
    ),
    (
        "uso",
        "Orden desconocida. Uso:\n{uso}",
        "Unknown command. Usage:\n{uso}",
        "未知命令。用法：\n{uso}",
    ),
    (
        "ahora_no",
        "Eso no se puede hacer con la tarea como está ahora.",
        "That can’t be done with the task as it is now.",
        "任务处于当前状态时无法执行此操作。",
    ),
    (
        "circulo",
        "Así las tareas se esperarían unas a otras y no empezaría ninguna.",
        "That would make the tasks wait for each other, and none would start.",
        "这样任务会互相等待，一个都不会开始。",
    ),
    (
        "encargo",
        "Falta lo que hay que hacer, o es demasiado largo.",
        "The request is missing or too long.",
        "缺少任务内容，或内容过长。",
    ),
    (
        "entrada",
        "No entiendo lo que ha llegado por la entrada: tiene que ser JSON.",
        "The input could not be understood: it must be JSON.",
        "无法理解输入内容：必须是 JSON。",
    ),
    (
        "espera_contexto",
        "{modelo} no tiene sitio para otra conversación hasta que acabe alguna.",
        "{modelo} has no room for another conversation until one finishes.",
        "在某个对话结束之前，{modelo} 没有空间容纳新的对话。",
    ),
    (
        "espera_dudosa_tras",
        "«{tarea}» ha acabado con algo pendiente. Míralo: si te vale, dala por buena y esta sigue.",
        "“{tarea}” finished with something still open. Take a look: if you are happy with it, approve it and this one goes on.",
        "“{tarea}”已结束，但仍有待处理的问题。请查看：如果可以接受，请确认它，此任务就会继续。",
    ),
    (
        "espera_encendiendo",
        "Se está encendiendo {modelo}. Después se mira si cabe.",
        "{modelo} is loading. Brida will check for room afterwards.",
        "{modelo} 正在加载，之后会检查是否还有空间。",
    ),
    (
        "espera_lista_tras",
        "«{tarea}» ha acabado. Llévala a tu carpeta y esta empieza.",
        "“{tarea}” is done. Take it to your folder and this one starts.",
        "“{tarea}”已完成。将它带入你的文件夹后，此任务就会开始。",
    ),
    (
        "espera_memoria",
        "{modelo} pide unos {pide} GB de memoria y ahora no quedan. Empieza cuando se liberen.",
        "{modelo} needs about {pide} GB of memory, which isn’t free right now. It starts when it is.",
        "{modelo} 约需 {pide} GB 内存，目前不够。释放后开始。",
    ),
    (
        "espera_otro_modelo",
        "Hay algo en marcha con {modelo}, y no pueden estar encendidos los dos. Empieza cuando acabe.",
        "Something is running with {modelo}, and both models can't be on at once. It starts when that finishes.",
        "{modelo} 正在工作，两个模型不能同时开启。等它完成后开始。",
    ),
    (
        "espera_parada_tras",
        "Iba a empezar con «{tarea}» en tu carpeta, y esa se ha parado. Mira qué le pasa.",
        "It was going to start once “{tarea}” was in your folder, but that one has stopped. Check what happened to it.",
        "它原本要等“{tarea}”进入你的文件夹后开始，但该任务已停止。请查看原因。",
    ),
    (
        "espera_peticiones",
        "{modelo} ya atiende a {trabajan}, que es lo que puede a la vez.",
        "{modelo} is already serving {trabajan}, which is all it can handle at once.",
        "{modelo} 已在同时处理 {trabajan} 个任务，达到上限。",
    ),
    (
        "espera_presion",
        "El Mac anda justo de memoria. Empezará cuando baje.",
        "This Mac is low on memory. It will start when that eases.",
        "这台 Mac 内存紧张，缓解后会开始。",
    ),
    (
        "espera_procesos",
        "Para compilar y probar hacen falta unos {pide} GB y quedan {quedan}.",
        "Building and testing needs about {pide} GB, and {quedan} GB is free.",
        "编译和测试大约需要 {pide} GB，目前可用 {quedan} GB。",
    ),
    (
        "espera_sin_saber",
        "No se ha podido calcular si cabe su modelo. Se vuelve a mirar enseguida.",
        "Could not work out whether its model fits. Brida will check again shortly.",
        "无法计算其模型是否放得下，稍后会再次检查。",
    ),
    (
        "espera_sola_tras",
        "Sigue sola cuando acabe «{tarea}».",
        "It goes on by itself when “{tarea}” is done.",
        "“{tarea}”完成后会自动继续。",
    ),
    (
        "espera_tras",
        "Empieza cuando «{tarea}» esté en tu carpeta.",
        "It starts once “{tarea}” is in your folder.",
        "当“{tarea}”进入你的文件夹后开始。",
    ),
    (
        "espera_turno",
        "Hay otras delante.",
        "There are others ahead.",
        "前面还有其他任务。",
    ),
    (
        "modelo",
        "«{modelo}» no es un modelo.",
        "“{modelo}” is not a model.",
        "“{modelo}”不是模型。",
    ),
    (
        "nada_que_pedir",
        "Eso ya se le ha pedido. Escribe algo nuevo.",
        "That has already been asked for. Write something new.",
        "这些已经提出过了。请写点新的内容。",
    ),
    (
        "no_hay_pregunta",
        "Esa pregunta ya está contestada.",
        "That question has already been answered.",
        "该问题已经回答过了。",
    ),
    (
        "no_hay_tarea",
        "No hay ninguna tarea «{id}».",
        "There is no task “{id}”.",
        "没有任务“{id}”。",
    ),
    (
        "no_le_toca",
        "A esta tarea aún no le toca: la abre Brida cuando hay sitio.",
        "It is not this task’s turn yet: Brida opens it when there is room.",
        "还没轮到此任务：有空间时 Brida 会打开它。",
    ),
    (
        "parada_cerrada",
        "Se cerró su programa.",
        "Its program was closed.",
        "其程序已关闭。",
    ),
    (
        "parada_minutos",
        "Ha llegado a su tope de tiempo.",
        "It has reached its time limit.",
        "已达到时间上限。",
    ),
    (
        "parada_modelo",
        "El modelo falla, también después de volver a intentarlo.",
        "The model fails, even after trying again.",
        "模型出错，重试后仍然失败。",
    ),
    (
        "parada_no_abre",
        "Su programa no llega a abrirse.",
        "Its program does not open.",
        "其程序无法打开。",
    ),
    (
        "parada_pedida",
        "La has parado tú.",
        "You stopped it.",
        "你已将其停止。",
    ),
    (
        "parada_programa",
        "Su programa se ha cerrado solo dos veces.",
        "Its program has closed by itself twice.",
        "其程序已两次自行关闭。",
    ),
    (
        "parada_sin_cerrar",
        "No se ha podido cerrar del todo lo que tenía abierto, así que no ha seguido. Vuelve a intentarlo.",
        "What it had open could not be fully closed, so it did not go on. Try again.",
        "无法完全关闭其打开的内容，因此未能继续。请重试。",
    ),
    (
        "parada_tokens",
        "Ha llegado a su tope de tokens.",
        "It has reached its token limit.",
        "已达到 token 上限。",
    ),
    (
        "persona_cuenta",
        "Pide que entres en una cuenta.",
        "It asks you to sign in to an account.",
        "它要求你登录账户。",
    ),
    (
        "persona_descartada",
        "Iba después de «{tarea}», que se ha descartado. ¿Empieza igualmente?",
        "It was waiting for “{tarea}”, which has been discarded. Start anyway?",
        "它原本排在“{tarea}”之后，而该任务已被放弃。仍要开始吗？",
    ),
    (
        "persona_internet",
        "Quiere conectarse a internet.",
        "It wants to connect to the internet.",
        "它想要连接互联网。",
    ),
    (
        "persona_permiso",
        "Pide permiso para seguir.",
        "It asks for permission to continue.",
        "它请求许可以继续。",
    ),
    (
        "persona_pregunta",
        "Te ha preguntado algo.",
        "It has asked you something.",
        "它向你提了一个问题。",
    ),
    (
        "repaso_leyendo",
        "Lo repasa {modelo}.",
        "{modelo} is reviewing it.",
        "{modelo} 正在复查。",
    ),
    (
        "repaso_leyendo_mismo",
        "Lo repasa el mismo modelo, en una conversación nueva: ahora no cabe otro.",
        "The same model is reviewing it in a new conversation: there is no room for another one right now.",
        "由同一模型在新对话中复查：目前没有空间运行其他模型。",
    ),
    (
        "repaso_por_leer",
        "Falta que lo lea otro modelo.",
        "Another model still has to read it.",
        "还需要另一个模型阅读。",
    ),
    (
        "repaso_por_probar",
        "Falta pasar las pruebas.",
        "The tests still have to run.",
        "还需要运行测试。",
    ),
    (
        "repaso_probando",
        "Se están pasando las pruebas.",
        "The tests are running.",
        "正在运行测试。",
    ),
    (
        "sola_con_varias",
        "Para seguir sola, una tarea solo puede ir detrás de otra.",
        "To go on by itself, a task can only follow one other task.",
        "要自动继续，任务只能跟在一个任务之后。",
    ),
    (
        "sola_en_otra_carpeta",
        "Para seguir sola, tiene que ser en la misma carpeta que la anterior.",
        "To go on by itself, it has to be in the same folder as the previous one.",
        "要自动继续，必须与前一个任务在同一文件夹中。",
    ),
    (
        "tarea_repetida",
        "Ya hay una tarea «{id}».",
        "There is already a task “{id}”.",
        "已存在任务“{id}”。",
    ),
    (
        "tareas_de_otra_version",
        "Las tareas son de una versión más nueva de Brida.",
        "The tasks belong to a newer version of Brida.",
        "这些任务来自更新版本的 Brida。",
    ),
    (
        "tareas_ilegibles",
        "No se entiende «{ruta}», donde se guardan las tareas. No se ha tocado.",
        "“{ruta}”, where the tasks are kept, can’t be read. It has not been changed.",
        "无法读取保存任务的“{ruta}”。该文件未被更改。",
    ),
    (
        "espera_cuenta",
        "{programa} no puede seguir ahora con tu cuenta: míralo en la tarea que lo dice. Esta empieza cuando se arregle.",
        "{programa} can’t go on with your account right now: check the task that says so. This one starts once that is sorted out.",
        "{programa} 目前无法继续使用你的账户：请查看提示此问题的任务。解决后此任务会开始。",
    ),
    (
        "parada_servicio",
        "El servicio de {programa} falla, también después de volver a intentarlo.",
        "{programa}’s service is failing, even after trying again.",
        "{programa} 的服务出错，重试后仍然失败。",
    ),
    (
        "persona_arranque",
        "{programa} se ha abierto y aún no ha dicho nada: seguramente te pregunta si te fías de esta carpeta. Contéstale en su terminal.",
        "{programa} has opened and hasn’t said anything yet: it is probably asking whether you trust this folder. Answer it in its terminal.",
        "{programa} 已打开但尚未有任何反馈：它可能在询问你是否信任此文件夹。请在其终端中回答。",
    ),
    (
        "persona_cupo",
        "{programa} se ha quedado sin cupo en tu cuenta. Cuando vuelvas a tener, pulsa «Seguir».",
        "{programa} has run out of usage on your account. Once you have more, press “Continue”.",
        "{programa} 在你账户中的用量已用完。恢复后，请点按“继续”。",
    ),
    (
        "persona_empezar",
        "{programa} trabaja con tu cuenta: empieza cuando se lo digas tú.",
        "{programa} works with your account: it starts when you say so.",
        "{programa} 使用你的账户工作：由你决定何时开始。",
    ),
    (
        "plan_circulo",
        "En el plan, unas tareas se esperan a otras y no empezaría ninguna.",
        "In the plan, tasks wait for each other and none would start.",
        "计划中的任务互相等待，一个都不会开始。",
    ),
    (
        "plan_ilegible",
        "El plan no se entiende. Vuelve a pedirlo o escribe tú las tareas.",
        "The plan can’t be understood. Ask for it again or write the tasks yourself.",
        "无法理解该计划。请重新生成，或自己编写任务。",
    ),
    (
        "plan_muchas",
        "El plan tiene {n} tareas y el máximo son {tope}. Pide menos cosas a la vez.",
        "The plan has {n} tasks and the limit is {tope}. Ask for fewer things at once.",
        "该计划有 {n} 个任务，上限为 {tope} 个。请一次少提一些要求。",
    ),
    (
        "plan_programa",
        "El plan pide «{programa}», que Brida no sabe usar en una tarea.",
        "The plan asks for “{programa}”, which Brida can’t use in a task.",
        "该计划要求使用“{programa}”，Brida 无法在任务中使用它。",
    ),
    (
        "plan_vacio",
        "No ha salido ninguna tarea que repartir. Prueba a pedirlo de otra manera.",
        "No tasks came out of it. Try asking in a different way.",
        "没有得到可分配的任务。请换一种方式描述。",
    ),
    (
        "repaso_sin_modelo",
        "En este Mac no hay ningún modelo que pueda leer los cambios.",
        "There is no model on this Mac that can read the changes.",
        "这台 Mac 上没有可以阅读这些更改的模型。",
    ),
];

/// La frase de un fallo en `idioma` (`es`, `en` o `zh-Hans`).
/// El código tal como está en la tabla, si tiene frase.
pub(crate) fn clave(codigo: &str) -> Option<&'static str> {
    FRASES.iter().find(|(c, ..)| *c == codigo).map(|(c, ..)| *c)
}

pub(crate) fn frase(fallo: &Fallo, idioma: &str) -> String {
    let hallada = FRASES.iter().find(|(codigo, ..)| *codigo == fallo.codigo());
    let Some((_, es, en, zh)) = hallada else {
        return fallo.codigo().to_owned();
    };
    let mut frase = match idioma {
        "en" => en,
        "zh-Hans" | "zh" => zh,
        _ => es,
    }
    .to_string();
    for (clave, valor) in fallo.datos() {
        let dicho = match valor {
            Value::String(texto) => texto.clone(),
            otro => otro.to_string(),
        };
        frase = frase.replace(&format!("{{{clave}}}"), &dicho);
    }
    frase
}

#[cfg(test)]
mod pruebas {
    use super::{FRASES, frase};
    use crate::fallo::Fallo;

    /// Los datos que nombra una frase.
    fn datos(frase: &str) -> Vec<&str> {
        let mut hallados: Vec<&str> = frase
            .split('{')
            .skip(1)
            .filter_map(|r| r.split_once('}').map(|(d, _)| d))
            .collect();
        hallados.sort_unstable();
        hallados
    }

    #[test]
    fn los_tres_idiomas_dicen_los_mismos_datos() {
        for (codigo, es, en, zh) in FRASES {
            assert_eq!(datos(es), datos(en), "{codigo}");
            assert_eq!(datos(es), datos(zh), "{codigo}");
        }
    }

    /// Un código sin frase se le enseñaría tal cual a la persona.
    #[test]
    fn todos_los_codigos_tienen_frase() {
        let carpeta = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
        let archivos = [carpeta.join("tareas"), carpeta]
            .into_iter()
            .flat_map(|c| std::fs::read_dir(c).expect("src"))
            .map(|a| a.expect("archivo").path())
            .filter(|a| a.is_file());
        for archivo in archivos {
            let texto = std::fs::read_to_string(archivo).expect("se lee");
            for trozo in texto.split("Fallo::nuevo(\"").skip(1) {
                let codigo = trozo.split('"').next().unwrap_or("");
                assert!(
                    FRASES.iter().any(|(c, ..)| *c == codigo),
                    "sin frase: {codigo}"
                );
            }
        }
    }

    #[test]
    fn pone_los_datos() {
        let fallo = Fallo::nuevo("no_hay_guardado").con("n", 7);
        assert_eq!(frase(&fallo, "es"), "Esta copia no tiene el guardado 7.");
        assert_eq!(frase(&fallo, "en"), "This copy has no save number 7.");
    }
}
