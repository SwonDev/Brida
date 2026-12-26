//
//  Protagonista.metal — revelado por cuadros, en la tarjeta gráfica
//
//  Cada cuadro se enciende cuando el barrido diagonal supera su umbral de la trama ordenada: el mismo
//  grano que el fondo y los iconos. Sin azar: la misma imagen se revela siempre igual.
//

#include <SwiftUI/SwiftUI_Metal.h>
#include <metal_stdlib>
using namespace metal;

constant float tramaRevelado[16] = {
    0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0,
    3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0
};

[[ stitchable ]] half4 revelaPorCuadros(float2 posicion, half4 color, float4 marco, float progreso, float lado) {
    float2 punto = posicion - marco.xy;
    int2 celda = int2(floor(punto / max(lado, 1.0)));
    int indice = (celda.y & 3) * 4 + (celda.x & 3);
    float umbral = (tramaRevelado[indice] + 0.5) / 16.0;
    float2 fraccion = (float2(celda) + 0.5) * lado / max(marco.zw, float2(1.0));
    float diagonal = saturate((fraccion.x + fraccion.y) * 0.5);
    // El barrido ocupa 0,6 del recorrido y la trama reparte el 0,4 restante.
    float llegada = diagonal * 0.6 + umbral * 0.4;
    return progreso >= llegada ? color : half4(0.0);
}
