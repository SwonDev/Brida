//
//  HazBordeTramado.metal — tramo de luz que recorre el borde del campo mientras hay trabajo
//

#include <metal_stdlib>
using namespace metal;

struct SalidaVerticeHaz {
    float4 posicion [[position]];
};

struct UniformesHazBorde {
    float2 tamano;
    float tiempo;
    float duracion;
    float longitud;
    float grosor;
    float intensidad;
    float niveles;
    float4 acento;
};

constant float hazBayer[16] = {
    0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0,
    3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0
};

vertex SalidaVerticeHaz verticeHazBorde(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    SalidaVerticeHaz salida;
    salida.posicion = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return salida;
}

fragment half4 fragmentoHazBorde(
    SalidaVerticeHaz entrada [[stage_in]],
    constant UniformesHazBorde& u [[buffer(0)]]) {
    float2 tam = max(u.tamano, float2(1.0));
    float2 centro = entrada.posicion.xy - tam * 0.5;
    float2 medio = tam * 0.5;
    // Los campos de Brida usan reglas rectas según DESIGN.md.
    float radio = 0.0;
    float2 q = abs(centro) - (medio - radio);
    float sd = length(max(q, float2(0.0))) + min(max(q.x, q.y), 0.0) - radio;
    // El trazo entero cae hacia dentro del campo: fuera no hay lienzo donde pintarlo.
    if (sd < -max(u.grosor, 0.4)) { return half4(0.0h); }

    // Fase estable alrededor del perímetro y ventana corta con cola decreciente.
    float ancho = tam.x;
    float alto = tam.y;
    float perimetro = 2.0 * (ancho + alto);
    float arriba = abs(centro.y + medio.y);
    float derecha = abs(centro.x - medio.x);
    float abajo = abs(centro.y - medio.y);
    float izquierda = abs(centro.x + medio.x);
    float recorrido;
    if (arriba <= derecha && arriba <= abajo && arriba <= izquierda) {
        recorrido = centro.x + medio.x;
    } else if (derecha <= abajo && derecha <= izquierda) {
        recorrido = ancho + centro.y + medio.y;
    } else if (abajo <= izquierda) {
        recorrido = ancho + alto + medio.x - centro.x;
    } else {
        recorrido = 2.0 * ancho + alto + medio.y - centro.y;
    }
    float fase = fract(recorrido / perimetro - u.tiempo / max(u.duracion, 0.1));
    float cola = 1.0 - fase / max(u.longitud, 0.01);
    if (cola <= 0.0) { return half4(0.0h); }

    // Bayer 4×4: celdas y niveles constantes entre fotogramas.
    int2 celda = int2(floor(entrada.posicion.xy / 3.2));
    int indice = ((celda.y & 3) * 4) + (celda.x & 3);
    float umbral = (hazBayer[indice] + 0.5) / 16.0;
    float luz = pow(clamp(cola, 0.0, 1.0), 1.25) * u.intensidad;
    float nivel = floor(luz * u.niveles) / max(u.niveles, 1.0);
    if (nivel <= umbral) { return half4(0.0h); }
    return half4(half3(u.acento.rgb), half(nivel));
}
