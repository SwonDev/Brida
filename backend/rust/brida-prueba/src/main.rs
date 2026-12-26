//! Binario de prueba mínimo del workspace: ejercita `brida-nucleo` (y el gestor de `brida-ordenes`)
//! de punta a punta con el entorno aislado (`HOME` y `BRIDA_TMP`). No es producto.
//!
//! `brida-prueba gestor-http --instancia <i> --puerto <p>` sirve el gestor de `mcode-servidor` de
//! `brida-ordenes` en un puerto de pruebas, con su `main`. Lo usan las pruebas de `tests/`.

use brida_nucleo::{Cerrojo, Error, RutasBrida, ejecutar, escribir};

#[expect(
    clippy::print_stderr,
    reason = "el binario de prueba informa sus fallos por stderr"
)]
fn main() {
    let argumentos: Vec<String> = std::env::args().skip(1).collect();
    if argumentos.first().map(String::as_str) == Some("registro-actualizar-json") {
        let codigo = brida_ordenes::registro_de_prueba(argumentos.get(1..).unwrap_or_default());
        std::process::exit(i32::from(codigo));
    }
    if argumentos.first().map(String::as_str) == Some("facetas-json") {
        std::process::exit(i32::from(brida_ordenes::facetas_de_prueba()));
    }
    if argumentos.first().map(String::as_str) == Some("brida-mcp-json") {
        let codigo = brida_ordenes::brida_mcp_de_prueba(argumentos.get(1..).unwrap_or_default());
        std::process::exit(i32::from(codigo));
    }
    if argumentos.first().map(String::as_str) == Some("gestor-http") {
        let codigo = brida_ordenes::gestor_de_prueba(argumentos.get(1..).unwrap_or_default());
        std::process::exit(i32::from(codigo));
    }
    if let Err(error) = operar() {
        eprintln!("brida-prueba: {error}");
        std::process::exit(1);
    }
}

#[expect(
    clippy::print_stdout,
    reason = "el binario de prueba informa su resultado por stdout"
)]
fn operar() -> Result<(), Error> {
    let rutas = RutasBrida::del_entorno()?;
    let datos = rutas
        .raiz_datos()?
        .unwrap_or_else(|| "(troncal declarado, no disponible)".to_owned());
    println!("home:   {}", rutas.home());
    println!("tmp:    {}", rutas.tmp());
    println!("datos:  {datos}");
    println!("config: {}", rutas.config_dir());
    println!("almacén: {}", rutas.almacen());

    let tmp = std::path::Path::new(rutas.tmp());
    let estado = tmp.join("brida-prueba-estado.json");
    escribir(&estado, b"brida-nucleo OK\n")?;
    let ruta_cerrojo = tmp.join("brida-prueba.lock");
    let cerrojo = Cerrojo::tomar(&ruta_cerrojo)?;
    if !matches!(
        Cerrojo::intentar(&ruta_cerrojo),
        Err(Error::CerrojoOcupado { .. })
    ) {
        return Err(Error::io(
            "al verificar que el cerrojo ocupado no se adquiere",
            std::io::Error::other("Cerrojo::intentar no rechazó el cerrojo tomado"),
        ));
    }
    let salida = ejecutar("/bin/echo", &["brida-prueba OK"], 4096)?;
    let codigo = salida
        .codigo
        .map_or_else(|| "señal".to_owned(), |codigo| codigo.to_string());
    println!(
        "proceso: codigo {codigo}, stdout «{}»",
        String::from_utf8_lossy(&salida.stdout)
    );
    drop(cerrojo);
    let intento = Cerrojo::intentar(&ruta_cerrojo)?;
    drop(intento);
    let contenido =
        std::fs::read(&estado).map_err(|causa| Error::io("al releer el estado escrito", causa))?;
    println!(
        "estado:   {} <- {}",
        estado.display(),
        String::from_utf8_lossy(&contenido)
    );
    Ok(())
}
