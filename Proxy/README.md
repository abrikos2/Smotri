Build with the shared Smotri scheme on macOS. The Build pre-action compiles and tests a universal static library in DerivedData. First build requires internet access. The Go toolchain stays in DerivedData and modules use Go's cache. No runtime installer or external executable is used.

Embedded engine: [Xray-core v1.260327.0](https://github.com/XTLS/Xray-core/tree/v1.260327.0), MPL-2.0, unmodified. Preserve upstream and dependency license notices when distributing the app.
