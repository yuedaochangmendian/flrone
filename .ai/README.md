# `.ai/` — editor / AI assistant assets

`.ai/roo/` holds the Roo Code + OpenSpec command and skill definitions (`opsx-*`
commands, `openspec-*` skills) that used to live in the repository root as
`.roo/`. They are editor/assistant configuration only — the Gradle build, CI and
the app never read them.

If you use Roo Code and want it to discover them again, point Roo at this
directory, or restore the conventional location:

```sh
mv .ai/roo .roo
```
