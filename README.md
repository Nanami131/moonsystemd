# moonsystemd

An offline systemd analysis library for MoonBit. The root package is independent
of host I/O. The CLI lives in `cmd/main`.

```sh
moon check --deny-warn
moon test --target all
moon run cmd/main --target native -- --version
```
