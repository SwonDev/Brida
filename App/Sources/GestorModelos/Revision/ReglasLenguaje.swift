//
//  ReglasLenguaje.swift — lo que distingue a cada lenguaje: sus palabras, sus comentarios y sus cadenas
//

import Foundation

/// Los lenguajes con la misma forma: palabras, cadenas entre comillas y comentarios.
nonisolated struct ReglasLenguaje: Sendable {
    let claves: Set<String>
    /// Palabras que solo son del lenguaje delante de otra cosa: `data class` lo es y `data = 1` no.
    var blandas: Set<String> = []
    let tipos: Set<String>
    /// Las que van delante del nombre de una función, y del de un tipo.
    var deFuncion: Set<String> = []
    var deTipo: Set<String> = []
    var comentario = "//"
    var bloques = true
    /// `/* /* */ */` acaba en el segundo.
    var bloquesAnidados = false
    var comillaSimple = true
    var triples = false
    var directivas = false
    /// `@algo` es del lenguaje.
    var arrobas: CategoriaSintaxis?

    static func de(_ lenguaje: LenguajeRevision) -> ReglasLenguaje? { todas[lenguaje] }

    static func palabras(_ texto: String) -> Set<String> { Set(texto.split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static let clavesJS = "async await break case catch class const continue debugger default delete do else export extends false finally for function if import in instanceof let new null return super switch this throw true try typeof undefined var void while yield"
    private static let tiposJS = "Array Object String Number Boolean Promise Map Set WeakMap WeakSet Date RegExp Error JSON Math Symbol BigInt"
    private static let typescript = ReglasLenguaje(
        claves: palabras(clavesJS + " enum implements interface private protected public"),
        blandas: palabras("of from as get set static type declare abstract namespace module readonly is infer keyof satisfies asserts using override unique global"),
        tipos: palabras(tiposJS + " string number boolean any unknown never object bigint symbol Record Partial Required Readonly Pick Omit"),
        deFuncion: ["function"], deTipo: palabras("class interface enum type namespace"), arrobas: .tipo)
    private static let clavesC = "auto break case const continue default do else enum extern for goto if inline register return sizeof static struct switch typedef union volatile while true false NULL nullptr"
    private static let tiposC = "void char short int long float double signed unsigned bool size_t ssize_t ptrdiff_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t intptr_t uintptr_t wchar_t"

    private static let todas: [LenguajeRevision: ReglasLenguaje] = [
        .swift: ReglasLenguaje(
            claves: palabras("associatedtype class deinit enum extension fileprivate func import init inout internal let operator private protocol public rethrows static struct subscript typealias var break case catch continue default defer do else fallthrough for guard if in repeat return throw switch where while as false is nil self Self super throws true try async await nonisolated isolated"),
            blandas: palabras("actor some any open package macro mutating nonmutating override final convenience required lazy weak unowned dynamic indirect optional consuming borrowing get set willSet didSet precedencegroup"),
            tipos: palabras("Int Double Float Bool String Character Void Error Optional Array Dictionary Set Result Never Any UInt Int32 Int64 UInt8 UInt16 UInt32 UInt64 Data URL CGFloat"),
            deFuncion: ["func"], deTipo: palabras("class struct enum protocol extension typealias actor associatedtype"),
            bloquesAnidados: true, comillaSimple: false, triples: true, directivas: true, arrobas: .tipo),
        .rust: ReglasLenguaje(
            claves: palabras("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
            blandas: ["union"],
            tipos: palabras("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Result Box Rc Arc"),
            deFuncion: ["fn"], deTipo: palabras("struct enum trait type union"), bloquesAnidados: true),
        .c: ReglasLenguaje(claves: palabras(clavesC + " restrict"), tipos: palabras(tiposC + " FILE"),
                           deTipo: palabras("struct enum union"), directivas: true),
        .cpp: ReglasLenguaje(
            claves: palabras(clavesC + " alignas alignof asm catch class concept consteval constexpr constinit const_cast co_await co_return co_yield decltype delete dynamic_cast explicit export friend mutable namespace new noexcept operator private protected public reinterpret_cast requires static_assert static_cast template this thread_local throw try typeid typename using virtual"),
            blandas: palabras("override final"),
            tipos: palabras(tiposC + " string vector map set unordered_map unordered_set optional variant pair tuple unique_ptr shared_ptr weak_ptr string_view array"),
            deTipo: palabras("class struct enum union namespace"), directivas: true),
        .go: ReglasLenguaje(
            claves: palabras("break default func interface select case defer go map struct chan else goto package switch const fallthrough if range type continue for import return var true false nil iota"),
            tipos: palabras("bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr any comparable"),
            deFuncion: ["func"], deTipo: ["type"]),
        .java: ReglasLenguaje(
            claves: palabras("abstract assert break case catch class const continue default do else enum extends final finally for goto if implements import instanceof interface native new package private protected public return static strictfp super switch synchronized this throw throws transient try volatile while true false null"),
            blandas: palabras("var record sealed permits yield"),
            tipos: palabras("boolean byte char double float int long short void String Object Integer Long Double Float Boolean List Map Set Optional"),
            deTipo: palabras("class interface enum record"), triples: true, arrobas: .tipo),
        .kotlin: ReglasLenguaje(
            claves: palabras("as break class continue do else false for fun if in interface is null object package return super this throw true try typealias typeof val var when while catch finally import"),
            blandas: palabras("by constructor init get set where actual abstract annotation companion const crossinline data enum expect external final infix inline inner internal lateinit noinline open operator out override private protected public reified sealed suspend tailrec value vararg"),
            tipos: palabras("Int Long Short Byte Float Double Boolean Char String Unit Any Nothing Array List MutableList Map MutableMap Set MutableSet Pair Sequence"),
            deFuncion: ["fun"], deTipo: palabras("class interface object typealias"), bloquesAnidados: true, triples: true, arrobas: .tipo),
        .javascript: ReglasLenguaje(
            claves: palabras(clavesJS), blandas: palabras("of from as get set static"), tipos: palabras(tiposJS),
            deFuncion: ["function"], deTipo: ["class"], arrobas: .tipo),
        .typescript: typescript,
        .tsx: typescript,
        .gml: ReglasLenguaje(
            claves: palabras("var globalvar function constructor new delete static enum if else for while do until repeat with switch case default break continue return exit throw try catch finally and or not div mod xor begin end then self other all noone global true false undefined infinity"),
            tipos: palabras("NaN pi"), deFuncion: ["function"], deTipo: ["enum"], directivas: true),
        .python: ReglasLenguaje(
            claves: palabras("False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield self cls"),
            blandas: palabras("match case"),
            tipos: palabras("int float complex str bool list dict set tuple bytes bytearray frozenset object"),
            deFuncion: ["def"], deTipo: ["class"], comentario: "#", bloques: false, triples: true, arrobas: .funcion),
    ]

    // MARK: Los que tienen su propia forma

    static let sql = palabras("add all alter and any as asc authorization begin between by cascade case cast check collate column commit conflict constraint create cross current_date current_time current_timestamp database default delete desc distinct do drop else end escape except exists explain false fetch for foreign from full function grant group having if ilike in index inner insert intersect into is join key left like limit natural not null nulls offset on or order outer over partition primary procedure references replace returning returns right rollback row rows schema select set some table temporary then to trigger true truncate union unique update using values view when where while window with without")
    static let tiposSQL = palabras("bigint bigserial binary bit blob bool boolean bytea char character date datetime decimal double float int integer interval json jsonb numeric real serial smallint text time timestamp timestamptz uuid varchar")
    /// Solo lo son donde va una orden: `echo done` no acaba nada.
    static let shell = palabras("if then else elif fi for while until do done case esac function select time coproc return exit export local readonly declare typeset unset shift source alias set trap eval exec break continue true false")
    /// Detrás de estas empieza otra orden.
    static let shellSigueOrden = palabras("if then else elif while until do time coproc eval exec")
}
