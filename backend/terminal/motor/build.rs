//! El nombre con el que la app encuentra la biblioteca; sin esto llevaría la ruta de la carpeta de compilación.

fn main() {
    println!("cargo::rustc-cdylib-link-arg=-Wl,-install_name,@rpath/libbrida_terminal.dylib");
}
