//
//  FondoBrida.metal — los dibujos del fondo de la ventana, uno por estilo
//
//  Implementación propia, escrita desde la descripción de DESIGN.md («Fondo animado»).
//  Se dibujan unos pocos fotogramas sueltos; el movimiento lo pone Core Animation al fundirlos. Cada dibujo
//  devuelve un peso de 0 a 1 entre los dos colores del estilo, así que nunca pasa del tono comprobado.
//

#include <metal_stdlib>
using namespace metal;

struct UniformesFondo {
    float4 base;
    float4 tono;
    float2 tamano;   // en puntos
    float puntosPorPixel;
    float fase;      // 0…1 a lo largo de los fotogramas
    int estilo;      // en el orden de `DibujoFondo`
    int oscuro;
};

struct SalidaVerticeFondo {
    float4 posicion [[position]];
};

vertex SalidaVerticeFondo verticeFondo(uint indice [[vertex_id]]) {
    // Un solo triángulo que sobra por dos lados y cubre la ventana.
    const float2 esquinas[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    return { float4(esquinas[indice], 0.0, 1.0) };
}

// MARK: - Ondas: mar de fondo en terrazas

/// Altura (−1…1) de un oleaje que avanza en la dirección `rumbo` (radianes), con crestas cada `largo` puntos.
static float oleaje(float2 punto, float rumbo, float largo, float avance) {
    float2 sentido = float2(cos(rumbo), sin(rumbo));
    return sin((dot(punto, sentido) / largo - avance) * 2.0 * M_PI_F);
}

/// Umbral (0…1) de una trama ordenada de 4 × 4: entrelaza los bits de la columna y de la fila.
static float trama(uint2 cuadro) {
    uint x = cuadro.x & 3, y = cuadro.y & 3, cruz = x ^ y;
    uint orden = ((cruz & 1) << 3) | ((y & 1) << 2) | (cruz & 2) | ((y & 2) >> 1);
    return (float(orden) + 0.5) / 16.0;
}

static float ondas(float2 punto, float fase) {
    const float lado = 4.0;       // cuadros de 4 pt, como los iconos
    const float terrazas = 4.0;   // saltos de tono entre la base y la cresta
    const float orilla = 0.45;    // parte de cada terraza que se deshace en trama

    uint2 cuadro = uint2(punto / lado);
    float2 centro = (float2(cuadro) + 0.5) * lado;
    // La ola larga empuja a las otras dos, y así las crestas se curvan en vez de quedar rectas.
    float larga = oleaje(centro, 0.42, 760.0, fase * 0.30);
    float2 llevado = centro + float2(-46.0, 70.0) * larga;
    float media = oleaje(llevado, 1.18, 430.0, fase * 0.46);
    float corta = oleaje(llevado, -0.36, 290.0, fase * -0.38);
    float altura = 0.5 + 0.5 * (larga * 0.5 + media * 0.32 + corta * 0.18);

    float nivel = altura * terrazas;
    float terraza = floor(nivel);
    float subida = saturate((nivel - terraza - 1.0 + orilla) / orilla);
    return (terraza + step(trama(cuadro), subida)) / terrazas;
}

// MARK: - Seda: tela colgada

static float seda(float2 punto, float2 tamano, float fase) {
    float caida = punto.y / max(tamano.y, 1.0);
    // Los pliegues nacen juntos arriba y se abren al caer; el aire los mece de lado.
    float vaiven = 34.0 * sin(caida * 3.1 + fase * 1.7) + 15.0 * sin(caida * 7.3 - fase * 1.1);
    float pliegue = (punto.x + punto.y * 0.24 + vaiven) / mix(250.0, 390.0, caida);
    float vuelta = fract(pliegue);
    // Cada pliegue sube despacio hacia la luz y cae deprisa en su sombra.
    float luz = smoothstep(0.0, 0.68, vuelta) * (1.0 - smoothstep(0.68, 1.0, vuelta));
    float ancho = 0.72 + 0.28 * sin(floor(pliegue) * 2.4 + caida * 2.0);
    return luz * ancho;
}

/// Medio nivel de 8 bits de grano, para que un degradado tan corto no se vea a franjas.
static float grano(uint2 pixel) {
    uint n = pixel.x * 1973u + pixel.y * 9277u;
    n = (n ^ (n >> 7)) * 2654435761u;
    return (float(n >> 16) / 65535.0 - 0.5) / 255.0;
}

// MARK: - Ruido

static float azar(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

/// Ruido de valor suave, de 0 a 1.
static float ruido(float2 p) {
    float2 celda = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(azar(celda), azar(celda + float2(1, 0)), f.x),
               mix(azar(celda + float2(0, 1)), azar(celda + float2(1, 1)), f.x), f.y);
}

/// Los dibujos de filo duro no pasan por detrás de la cabecera: de 0 bajo el título y su frase a 1 donde ya hay cajas.
/// Cada uno se retira a su manera, por cuadros, puntos, bandas o piezas enteras, para que no parezca un velo encima.
static float bajoCabecera(float y) { return smoothstep(110.0, 260.0, y); }

static float nubes(float2 p) {
    return ruido(p) * 0.55 + ruido(p * 2.1 + 7.3) * 0.3 + ruido(p * 4.3 + 3.1) * 0.15;
}

// MARK: - Corriente (Vidrio): luz que cruza agua en calma

static float corriente(float2 p, float fase) {
    float2 q = p;
    for (int i = 1; i < 4; i++) {
        q.x += 76.0 / i * sin(q.y / 104.0 * i + i * 1.7 + fase * 1.1);
        q.y += 60.0 / i * cos(q.x / 120.0 * i + i - fase * 0.9);
    }
    float luz = 0.5 + 0.5 * sin(q.x / 140.0) * cos(q.y / 128.0);
    return pow(luz, 2.2);
}

// MARK: - Trama (Rotativa): el punto de imprenta de una foto muy ampliada

static float tramaImprenta(float2 p, float fase) {
    const float paso = 10.0;
    float2 girado = float2(p.x * 0.94 + p.y * 0.342, -p.x * 0.342 + p.y * 0.94);
    float gris = 0.5 + 0.5 * sin(p.x / 300.0 + sin(p.y / 180.0 + fase) * 1.2 + fase * 0.8) * cos(p.y / 340.0 - fase * 0.5);
    float distancia = length(fract(girado / paso) - 0.5) * paso;
    // Bajo la cabecera los puntos encogen hasta desaparecer, como en un degradado de imprenta.
    float radio = paso * 0.5 * gris * bajoCabecera(p.y);
    return smoothstep(1.0, -1.0, distancia - radio) * 0.9 * smoothstep(0.0, 1.2, radio);
}

// MARK: - Encofrado (Hormigón): la huella de las tablas, y el sol que pasa

static float encofrado(float2 p, float2 tamano, float fase) {
    const float tabla = 120.0;
    float numero = floor(p.x / tabla);
    float tono = azar(float2(numero, 3.0));
    float veta = (ruido(float2(p.x / 7.0 + numero * 40.0, p.y / 130.0)) - 0.5) * 0.35;
    float junta = step(fract(p.x / tabla) * tabla, 2.0) * 0.5;
    float sol = smoothstep(0.35, 0.0, abs((p.x + p.y * 0.6) / (tamano.x + tamano.y * 0.6) - 0.15 - fase * 0.7));
    return saturate(0.18 + tono * 0.42 + veta + junta - sol * 0.3);
}

// MARK: - Barrido (Fósforo): papel continuo de día, tubo de rayos de noche

static float barrido(float2 p, float2 tamano, float fase, bool oscuro) {
    if (!oscuro) {
        float banda = floor(p.y / 44.0);
        return fmod(banda, 2.0) * bajoCabecera(banda * 44.0);
    }
    float linea = fract(p.y / 6.0) < 0.34 ? 0.0 : 0.62;
    float haz = exp(-pow((p.y - fase * tamano.y) / 170.0, 2.0));
    float2 centro = (p / tamano - 0.5) * 2.0;
    float tubo = saturate(1.0 - dot(centro, centro) * 0.32);
    return linea * (0.45 + 0.55 * haz) * tubo;
}

// MARK: - Isóbatas (Carta náutica): el fondo del mar, curva a curva

static float isobatas(float2 p, float fase, bool oscuro) {
    float altura = nubes(p / 320.0 + float2(fase * 0.10, fase * 0.06)) * 9.0;
    float resto = fract(altura);
    float cota = floor(altura) / 9.0;
    float ancho = fwidth(altura) * 0.9;
    float curva = 1.0 - smoothstep(0.0, ancho, min(resto, 1.0 - resto));
    // Sobre el azul de noche la línea necesita más tinta que el color de cada fondo.
    return saturate(cota * 0.62 + curva * (oscuro ? 0.85 : 0.42));
}

// MARK: - Grafito (Cuaderno): sombreado a lápiz

static float grafito(float2 p, float fase) {
    float mancha = nubes(p / 230.0 + fase * 0.12);
    float pulso = ruido(p / 40.0) * 12.0;
    float raya = sin((p.x + p.y * 1.15 + pulso) * 0.62);
    float papel = 0.45 + 0.55 * ruido(p / 2.0);
    return smoothstep(0.5, 0.72, mancha) * smoothstep(0.1, 0.8, raya) * papel;
}

// MARK: - Polvo (Laca): oro espolvoreado sobre la laca

static float polvo(float2 p, float fase) {
    float brillo = smoothstep(0.35, 0.85, nubes(p / 400.0 + float2(fase * 0.16, 0.0)));
    float2 celda = floor(p / 4.0);
    float mota = step(0.978, azar(celda)) * smoothstep(0.42, 0.75, nubes(p / 260.0 + 11.0));
    float destello = 0.55 + 0.45 * sin(azar(celda + 9.0) * 6.283 + fase * 6.283);
    return saturate(brillo * 0.6 + mota * destello * 0.9);
}

// MARK: - Hojas (Invernadero): la sombra de las plantas en el cristal

static float hojas(float2 p, float2 tamano, float fase) {
    float sombra = 0.0;
    for (int i = 0; i < 16; i++) {
        float giro = i * 2.4;
        float vaiven = 0.10 * sin(fase * 3.1416 + i);
        float2 centro = float2(tamano.x * 0.55 + cos(giro) * (180.0 + i * 46.0),
                               90.0 + sin(giro) * (80.0 + i * 50.0)) + vaiven * 60.0;
        float rumbo = giro * 1.7 + vaiven;
        float2 d = p - centro;
        d = float2(d.x * cos(rumbo) + d.y * sin(rumbo), -d.x * sin(rumbo) + d.y * cos(rumbo));
        float largo = d.x / 200.0;
        if (abs(largo) >= 1.0) { continue; }
        float ancho = 54.0 * (1.0 - largo * largo);
        float cerca = float(i % 3) * 0.25 + 0.5;
        sombra = max(sombra, smoothstep(1.3, 0.55, abs(d.y) / max(ancho, 0.001)) * cerca);
    }
    return sombra * 0.9;
}

// MARK: - Horizonte (Cielo): del cenit a la línea del horizonte

static float horizonte(float2 p, float2 tamano, float fase, bool oscuro) {
    float alto = p.y / max(tamano.y, 1.0);
    float bruma = (nubes(float2(p.x / 620.0 + fase * 0.25, p.y / 150.0)) - 0.5) * 0.34;
    float cielo = smoothstep(oscuro ? 0.2 : 0.1, 1.08, alto + bruma * smoothstep(0.0, 0.6, alto));
    if (oscuro) {
        float2 celda = floor(p / 4.0);
        float estrella = step(0.9925, azar(celda)) * (1.0 - smoothstep(0.2, 0.7, alto));
        cielo = max(cielo, estrella * (0.45 + 0.55 * sin(azar(celda + 5.0) * 6.283 + fase * 6.283)));
    }
    return cielo;
}

// MARK: - Altavoz (Sintonía): la rejilla, y el sonido que la recorre

static float altavoz(float2 p, float2 tamano, float fase) {
    const float paso = 14.0;
    float fila = floor(p.y / paso);
    float2 celda = float2(p.x + fmod(fila, 2.0) * paso * 0.5, p.y);
    float distancia = length(fract(celda / paso) - 0.5) * paso;
    float2 cono = float2(tamano.x * 0.78, tamano.y * 0.72);
    float2 centro = (floor(celda / paso) + 0.5) * paso;
    float onda = 0.5 + 0.5 * sin(length(centro - cono) / 54.0 - fase * 6.283);
    return smoothstep(1.0, -1.0, distancia - (1.8 + 2.4 * onda));
}

// MARK: - Tramado (Tinta) y píxeles (Cartucho)

static float tramado(float2 p, float fase) {
    float gris = nubes(p / 360.0 + float2(fase * 0.22, fase * -0.14)) * 1.5 - 0.42 - (1.0 - bajoCabecera(p.y)) * 1.1;
    return step(trama(uint2(p / 4.0)), gris);
}

static float pixeles(float2 p, float fase) {
    float2 cuadro = floor(p / 20.0);
    float n = nubes(cuadro / 9.0 + float2(fase * 0.5, fase * 0.2)) - (1.0 - bajoCabecera(cuadro.y * 20.0)) * 0.6;
    if (n > 0.6) { return 1.0; }
    return n > 0.5 ? fmod(cuadro.x + cuadro.y, 2.0) * 0.8 : 0.0;
}

// MARK: - Azulejos (Azulejo): un zócalo en el que, de vez en cuando, gira una pieza

static float azulejos(float2 p, float fase) {
    const float lado = 84.0;
    float2 celda = floor(p / lado);
    float2 q = fract(p / lado) - 0.5;
    // Un rosetón entero en cada cruce, gire lo que gire a su alrededor.
    float flor = length(abs(q) - 0.5);
    float junta = step(0.5 - 0.9 / lado, max(abs(q.x), abs(q.y)));
    float vueltas = floor(azar(celda) * 4.0);
    // Una de cada cinco piezas da un cuarto de vuelta, cada una a su hora.
    float salida = azar(celda + 3.0) * 0.7;
    vueltas += step(0.8, azar(celda + 7.0)) * smoothstep(salida, salida + 0.28, fase);
    float giro = vueltas * M_PI_2_F;
    q = float2(q.x * cos(giro) - q.y * sin(giro), q.x * sin(giro) + q.y * cos(giro));
    // Dos cuartos de círculo que casan con los de la pieza vecina, la gire como la gire.
    float arco = min(abs(length(q + 0.5) - 0.5), abs(length(q - 0.5) - 0.5));
    const float filo = 1.1 / lado;
    float banda = smoothstep(0.105 + filo, 0.105 - filo, arco);
    float hueco = smoothstep(0.038 + filo, 0.038 - filo, arco);
    float petalo = smoothstep(0.20 + filo, 0.20 - filo, flor) - smoothstep(0.11 + filo, 0.11 - filo, flor);
    return max(junta * 0.45, saturate(banda * 0.95 - hueco * 0.6 + petalo * 0.8)) * bajoCabecera(celda.y * lado);
}

// MARK: - Pliegues (Papiroflexia): una hoja plegada, y la luz que la rodea

static float pliegues(float2 p, float fase) {
    const float lado = 150.0, k = 0.36602540378, g = 0.2113248654;
    float2 q = p / lado;
    // Una malla de triángulos; cada vértice tiene su altura y cada cara, por tanto, una sola inclinación.
    float2 a = floor(q + (q.x + q.y) * k);
    float2 x0 = q - a + (a.x + a.y) * g;
    float2 paso = x0.x > x0.y ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float2 x1 = x0 - paso + g, x2 = x0 - 1.0 + 2.0 * g;
    float ha = azar(a + 17.0), hb = azar(a + paso + 17.0), hc = azar(a + 18.0);
    float2 u = x0 - x1, v = x0 - x2;
    float area = u.x * v.y - u.y * v.x;
    float2 cuesta = float2((hb - ha) * v.y - (hc - ha) * u.y, (hc - ha) * u.x - (hb - ha) * v.x) / area;
    float rumbo = -2.2 + fase * 1.5;
    float luz = 0.5 + dot(cuesta, float2(cos(rumbo), sin(rumbo))) * 0.42;
    // El filo del pliegue coge un hilo de luz: la distancia a cada arista, en puntos.
    float3 peso = float3(0.0);
    peso.y = ((x0.x) * v.y - (x0.y) * v.x) / area;
    peso.z = ((x0.y) * u.x - (x0.x) * u.y) / area;
    peso.x = 1.0 - peso.y - peso.z;
    float filo = min(peso.x, min(peso.y, peso.z)) * lado * 0.7;
    return saturate(luz * 0.95 - (1.0 - smoothstep(0.4, 1.4, filo)) * 0.25);
}

fragment float4 fragmentoFondo(SalidaVerticeFondo entrada [[stage_in]],
                               constant UniformesFondo& u [[buffer(0)]]) {
    float2 punto = entrada.posicion.xy * u.puntosPorPixel;
    bool oscuro = u.oscuro != 0;
    float peso;
    switch (u.estilo) {
    case 0: peso = ondas(punto, u.fase); break;
    case 1: peso = seda(punto, u.tamano, u.fase); break;
    case 2: peso = corriente(punto, u.fase); break;
    case 3: peso = tramaImprenta(punto, u.fase); break;
    case 4: peso = encofrado(punto, u.tamano, u.fase); break;
    case 5: peso = barrido(punto, u.tamano, u.fase, oscuro); break;
    case 6: peso = isobatas(punto, u.fase, oscuro); break;
    case 7: peso = grafito(punto, u.fase); break;
    case 8: peso = polvo(punto, u.fase); break;
    case 9: peso = hojas(punto, u.tamano, u.fase); break;
    case 10: peso = horizonte(punto, u.tamano, u.fase, oscuro); break;
    case 11: peso = altavoz(punto, u.tamano, u.fase); break;
    case 12: peso = tramado(punto, u.fase); break;
    case 13: peso = pixeles(punto, u.fase); break;
    case 14: peso = azulejos(punto, u.fase); break;
    default: peso = pliegues(punto, u.fase); break;
    }
    float3 color = mix(u.base.rgb, u.tono.rgb, saturate(peso));
    // El grano evita franjas en los degradados; en los dibujos por cuadros ensuciaría el borde.
    bool porCuadros = u.estilo == 0 || u.estilo == 12 || u.estilo == 13;
    return float4(porCuadros ? color : color + grano(uint2(entrada.posicion.xy)), 1.0);
}
