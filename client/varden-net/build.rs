//! Links the bundled `librats` static archive into the client.
//!
//! `librats/` ships a prebuilt `librats.a` and no sources, so there is nothing to
//! build here -- only a link. The archive is C++, so the final link needs
//! `stdc++` alongside it. Search order: `$LIBRATS_DIR`, then the two layouts the
//! repo uses (`<repo>/librats` from `client/`, and a copied `./librats` inside a
//! release directory).

use std::path::{Path, PathBuf};

fn main() {
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").expect("CARGO_MANIFEST_DIR"));

    let candidates = [
        std::env::var("LIBRATS_DIR").ok().map(PathBuf::from),
        // `<repo>/librats` -- the crate sits at `client/varden-net`, so walk up.
        Some(manifest.join("../../librats")),
        // A copied `librats/` beside the crate or beside the binary crate, which
        // is the layout inside a release directory.
        Some(manifest.join("librats")),
        Some(manifest.join("../librats")),
    ];

    let dir = candidates
        .into_iter()
        .flatten()
        .find(|dir| dir.join("librats.a").is_file())
        .unwrap_or_else(|| {
            panic!(
                "librats.a not found. Looked in $LIBRATS_DIR, {}/../librats and {}/librats. \
                 Copy the archive there or set LIBRATS_DIR.",
                manifest.display(),
                manifest.display()
            )
        });

    let include = dir.join("include");
    println!("cargo:rustc-link-search=native={}", dir.display());
    // `static` (not a `rustc-link-arg`): link args apply only to the crate's own
    // artifact, so a `-l:librats.a` there leaves the *binary* that depends on this
    // library with undefined `rats_*` symbols. `rustc-link-lib` propagates to
    // every downstream link, which is what actually needs the archive.
    // `static:+verbatim=librats.a` links the file by its exact name, since the
    // archive is `librats.a` rather than the `liblibrats.a` cargo would infer.
    println!("cargo:rustc-link-lib=static:+verbatim=librats.a");
    // The archive is C++, so its runtime is required at the final link too.
    println!("cargo:rustc-link-lib=dylib=stdc++");
    println!("cargo:rustc-link-lib=dylib=pthread");
    println!("cargo:rustc-link-lib=dylib=dl");

    // Rust code does not include the C headers (the declarations are hand-written
    // in `src/net/ffi.rs`), but bindgen users and IDE tooling expect this.
    println!("cargo:include={}", include.display());

    println!("cargo:rerun-if-changed={}", dir.join("librats.a").display());
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-env-changed=LIBRATS_DIR");
}

#[allow(dead_code)]
fn exists(path: &Path) -> bool {
    path.is_file()
}
