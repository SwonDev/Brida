// Frontera entre Brida (Swift) y el motor del terminal (Rust).
//
// Todo se llama desde el hilo principal salvo `despertar`, que llega desde cualquiera. Los textos son UTF-8 y solo valen
// durante la llamada. `suceso` llega a mitad de una llamada: dentro de él no se puede llamar al motor. Tras un fallo interno el
// panel queda inerte y `brida_terminal_fotograma` devuelve BRIDA_TERMINAL_ROTO.
#ifndef BRIDA_TERMINAL_H
#define BRIDA_TERMINAL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct BridaTerminal BridaTerminal;

enum {
    BRIDA_SUCESO_TITULO = 1,
    BRIDA_SUCESO_CAMPANA = 2,
    BRIDA_SUCESO_COPIAR = 3,         // La persona copió: va al portapapeles.
    BRIDA_SUCESO_PROGRAMA_COPIA = 4, // Un programa quiere escribir en el portapapeles: decide la app.
    BRIDA_SUCESO_ABRIR = 5,          // La persona pulsó un enlace: decide la app.
    BRIDA_SUCESO_MENU = 6,           // «x y seleccion»
    BRIDA_SUCESO_PEDIR_PEGAR = 7,
    BRIDA_SUCESO_FIN = 8,            // Código de salida en texto.
    BRIDA_SUCESO_CORTADA = 9,        // «otra-version», «ajena», «abierta-en-otro» o vacío, si se perdió sin más.
    BRIDA_SUCESO_SECRETO = 10,       // «1» o «0»: el programa lee una contraseña.
    BRIDA_SUCESO_LISTA = 11,         // Ha llegado la pantalla de la sesión.
    // Qué dice el programa que hace (OSC 7501): «estado novedad motivo progreso frase», con «-» en lo que no dice; vacío, nada.
    BRIDA_SUCESO_ESTADO = 12,
};

enum {
    BRIDA_MOD_MAYUSCULAS = 1,
    BRIDA_MOD_CONTROL = 2,
    BRIDA_MOD_OPCION = 4,
    BRIDA_MOD_COMANDO = 8,
    BRIDA_MOD_OPCION_DERECHA = 16,
};

enum { BRIDA_RATON_MUEVE = 0, BRIDA_RATON_PULSA = 1, BRIDA_RATON_SUELTA = 2, BRIDA_RATON_SALE = 3 };

#define BRIDA_TERMINAL_QUIETO (-1.0)
#define BRIDA_TERMINAL_ROTO (-2.0)

typedef struct {
    void *_Nullable contexto;
    void (*_Nonnull despertar)(void *_Nullable contexto);
    void (*_Nonnull suceso)(void *_Nullable contexto, int32_t tipo, const uint8_t *_Nullable texto, size_t largo);
} BridaTerminalApp;

typedef struct {
    double ancho, alto; // puntos
    double escala;
    double letra; // Cuánto agranda la persona la letra; 1, su tamaño normal.
    size_t historial; // líneas
} BridaTerminalMedida;

// `capa` es un CAMetalLayer que vive más que el terminal, y `aspecto`, lo de `brida_terminal_aspecto`. Nulo si no hay sesión o GPU, o si
// el aspecto no está entero.
BridaTerminal *_Nullable brida_terminal_abrir(void *_Nonnull capa, const char *_Nonnull socket, BridaTerminalMedida medida,
                                              const char *_Nonnull aspecto, BridaTerminalApp app);
// Idioma de los textos del panel (BCP 47, por ejemplo «es» o «zh-Hans»); vale para los que se abran después.
void brida_terminal_idioma(const char *_Nonnull idioma);
// Suelta el panel. El programa sigue.
void brida_terminal_cerrar(BridaTerminal *_Nullable t);
// Termina el programa de la sesión.
void brida_terminal_terminar(BridaTerminal *_Nonnull t);

// Dibuja si hay algo que dibujar. Devuelve cuántos ms faltan para el siguiente fotograma (0: el próximo refresco).
double brida_terminal_fotograma(BridaTerminal *_Nonnull t);
void brida_terminal_medir(BridaTerminal *_Nonnull t, double ancho, double alto, double escala, double letra, bool arrastrando);
void brida_terminal_apariencia(BridaTerminal *_Nonnull t, bool reducir_movimiento, bool contraste);
// Colores, letra y esquinas, en el JSON de `AspectoMotor`. Falso si no está entero: el panel se queda como estaba.
bool brida_terminal_aspecto(BridaTerminal *_Nonnull t, const char *_Nonnull aspecto);
void brida_terminal_foco(BridaTerminal *_Nonnull t, bool foco);
void brida_terminal_visible(BridaTerminal *_Nonnull t, bool visible);

// Devuelven si el panel se quedó con la tecla; si no, sigue por el método de entrada.
bool brida_terminal_tecla(BridaTerminal *_Nonnull t, uint16_t codigo, const char *_Nonnull escribe,
                          const char *_Nonnull sin_modificar, uint32_t mods, bool baja, bool repite);
void brida_terminal_texto(BridaTerminal *_Nonnull t, const char *_Nonnull texto);
// Texto a medio componer; la selección va en bytes. Vacío lo quita.
void brida_terminal_marcado(BridaTerminal *_Nonnull t, const char *_Nonnull texto, size_t desde, size_t hasta);
void brida_terminal_pegar(BridaTerminal *_Nonnull t, const char *_Nonnull texto);
// Pega algo que no es texto (una imagen, con su tipo MIME). Falso si el programa no lo entiende: no le llega nada.
bool brida_terminal_pegar_como(BridaTerminal *_Nonnull t, const char *_Nonnull tipo, const uint8_t *_Nonnull datos, size_t largo);
bool brida_terminal_copiar(BridaTerminal *_Nonnull t);
void brida_terminal_seleccionar_todo(BridaTerminal *_Nonnull t);
void brida_terminal_limpiar(BridaTerminal *_Nonnull t);

// Busca sin distinguir mayúsculas en las celdas, su historial y la conversación, y lleva a uno: con un texto nuevo, al más reciente;
// con el mismo, `paso` más allá (negativo, hacia lo más antiguo). Vacío, quita las marcas. `actual` cuenta desde 1; 0, ninguno.
typedef struct {
    uint32_t actual, total;
} BridaTerminalHallados;
BridaTerminalHallados brida_terminal_buscar(BridaTerminal *_Nonnull t, const char *_Nonnull texto, int32_t paso);

void brida_terminal_raton(BridaTerminal *_Nonnull t, int32_t que, double x, double y, int32_t boton, uint32_t pulsaciones,
                          uint32_t mods);
// `fase` y `inercia`: 0 nada, 1 empieza, 2 sigue, 3 acaba, 4 cancelada.
void brida_terminal_rueda(BridaTerminal *_Nonnull t, double x, double y, double dx, double dy, bool precisa, int32_t fase,
                          int32_t inercia, uint32_t mods);

// Caja del cursor de texto (x, y, ancho, alto en puntos desde arriba). Falso si no hay.
bool brida_terminal_cursor(const BridaTerminal *_Nonnull t, double caja[_Nonnull 4]);
// 0 flecha, 1 texto, 2 mano.
int32_t brida_terminal_puntero(const BridaTerminal *_Nonnull t);

// Accesibilidad: la vista delega en el árbol del panel. Una sola vez, antes de enseñarla; la vista vive hasta cerrar.
void brida_terminal_accesibilidad(BridaTerminal *_Nonnull t, void *_Nonnull vista);

// Medidas para las pruebas.
typedef struct {
    uint64_t fotogramas;
    uint64_t con_salida; // Los que enseñan algo nuevo del programa.
    double ms_ultimo;
    double ms_peor;
    uint32_t superficies;
    uint16_t columnas, filas;
} BridaTerminalMedidas;
BridaTerminalMedidas brida_terminal_medidas(BridaTerminal *_Nonnull t, bool a_cero);

#endif
