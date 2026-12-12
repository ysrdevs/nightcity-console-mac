# Offline GOG script preparation

This developer check links the existing compatibility planner and catalog.
It does not enable GOG in the launcher, importer, or runtime.

Use a disposable fixture with only the following copied files.

- `Cyberpunk2077.app/Contents/Info.plist` from GOG 2.5.1 build 5832355
- `r6/cache/final.redscripts` from the same build, with its stock SHA-256
- `r6/scripts/**/*.reds` and optionally `red4ext/plugins/NightCityRuntime/scripts/**/*.reds`

On macOS with .NET 8, run the check from the repository root.

```sh
dotnet run --project tools/gog-script-check -- /path/to/disposable-fixture
```

The input stays unchanged. The JSON result gives the path of a fresh temporary
copy and the number of scripts updated there. Use that copy for an isolated
compiler check and discard it afterwards. The tool rejects app executables,
links, and unrelated files. Script preparation alone cannot establish native
compatibility or confirm behavior in the game.
