# Migrating to MosaicKit 2.2.0

Applications using MosaicKit 2.1.1 can upgrade by updating their Swift package dependency.
The public API, saved configuration format, output naming and deployment targets remain compatible.

## Updating Tessera

After the 2.2.0 tag is available, update the MosaicKit version in Tessera’s
`project.yml` and resolve the package as usual. Existing generation, preview and
scene-cache calls continue to work. Previously generated outputs keep their paths.

## Choosing a product

Link `MosaicKit` for the core library, including GIF and HEIC animations. Clients that
write still or animated WebP also link `MosaicKitWebP` and call `MosaicKitWebP.register()`
once at startup. Both products now have DocC documentation. The Quick Start includes
the Foundation import required by its standalone example.

## Contributing to the package

The repository checks Swift formatting, complementary SwiftLint rules, documentation
links and the first Quick Start example in CI. Contributors can run
`scripts/check-style.sh` and `scripts/check-docc.sh "$(mktemp -d)"` from the package root.
The tool versions and formatting command are in [CONTRIBUTING.md](CONTRIBUTING.md).
These tools run during development of MosaicKit and add no client build dependency.
