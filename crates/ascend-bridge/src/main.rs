fn main() {
    if let Err(error) = ascend_runtime::run_stdio() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
