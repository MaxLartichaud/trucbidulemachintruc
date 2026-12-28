# trucbidulemachintruc

A pinned Pumpkin/PatchBukkit integration for running Bukkit, Spigot and Paper plugins.

## Run

Install Java 25+ and stable Rust, then run:

```bash
./run.sh
```

The script fetches the pinned upstream sources if needed, applies the patches in
`patches/`, builds Pumpkin and PatchBukkit, and starts Pumpkin from `run/`. Place
Bukkit/Paper plugin JARs in `run/patchbukkit/patchbukkit-plugins/`. The first start
also downloads and patches the configured Paper server.

```bash
./run.sh setup       # fetch and patch sources only
./run.sh build       # build the Java JAR, native plugin, and Pumpkin
./run.sh test        # run focused tests and validate the Pumpkin WIT API
./run.sh --release   # build and run optimized binaries
```

Pass Pumpkin arguments after `--`, for example `./run.sh -- --init-settings`.
